import Foundation

/// The window's steps on a simulated receiver, with the user replugging it when asked.
@main
struct ReceiverFlowTests {
    nonisolated(unsafe) static var device = FakeReceiver([])
    nonisolated(unsafe) static var sent: [String] = []
    nonisolated(unsafe) static var missed = false
    @MainActor static var plugged: UInt64 = 1
    static func check(_ ok: Bool, _ name: String) { guard ok else { fatalError("FAIL: \(name)") } }

    @MainActor static func settle(_ flow: ReceiverFlow) async throws {
        for _ in 0..<60_000 where flow.busy { try await Task.sleep(for: .milliseconds(1)) }
        check(!flow.busy, "step finished")
    }

    @MainActor static func replug(_ flow: ReceiverFlow) async throws {
        check(flow.phase == .unplug, "asked to unplug: \(flow.phase)")
        let now = Date()
        func scan(_ receiver: UInt64?, empty: Bool, _ seconds: Double) { flow.refreshed(receiver: receiver, empty: empty, at: now + seconds) }
        // Still there, then in another USB mode with a short gap: not a replug.
        for (id, empty, time) in [(plugged, false, 0.0), (nil, true, 2), (nil, false, 4), (nil, true, 6), (plugged + 100, false, 7)] as [(UInt64?, Bool, Double)] {
            scan(id, empty: empty, time)
            check(flow.phase == .unplug, "no replug yet")
        }
        scan(nil, empty: true, 10); scan(nil, empty: true, 12)
        check(flow.phase == .plug, "asked to plug in")
        scan(plugged, empty: false, 13)
        check(flow.phase == .plug, "the old connection is not a replug")
        device.replug(); plugged += 1
        scan(plugged, empty: false, 14)
        try await settle(flow)
    }

    @MainActor static func home() throws {
        check(ReceiverJob.unlocked.isEmpty, "writing the dongle is locked")
        let usual = USBDevice(id: 1, product: 0x10A8, revision: 0x0521), early = USBDevice(id: 1, product: 0x10A8, revision: 0x0519)
        let xbox = USBDevice(id: 2, product: 0x10A9, revision: 0x0519), pad = USBDevice(id: 3, product: 0x10A7, revision: 0x0544)
        check(usual.version == "5.2.1", "version")
        let choice = Home()
        check(choice.goals == [.ios] && choice.console == nil, "first choice")
        choice.toggle(.xbox360); check(choice.goals == [.ios, .xbox360], "the controller and one Xbox")
        choice.toggle(.series); check(choice.goals == [.ios, .series], "one Xbox replaces the other")
        choice.dongleDone = true
        choice.toggle(.factory); check(!choice.dongleDone, "a new choice starts from step 1"); check(choice.goals == [.factory] && choice.console == .factory, "going back stands alone")
        do { // Another dongle put in within the four seconds.
            func done(_ goal: Goal, _ device: USBDevice) -> Home { let home = Home(goals: [goal]); home.dongleDone = true; _ = home.refresh(scan: { [device] }); return home }
            check(!done(.series, USBDevice(id: 5, product: 0x10A9, revision: 0x0619)).dongleDone, "the Xbox 360 one is not ready for Series")
            check(!done(.factory, USBDevice(id: 5, product: 0x10A8, revision: 0x0521)).dongleDone && done(.factory, USBDevice(id: 5, product: 0x1004, revision: 0x0152)).dongleDone, "only a retail one is ready there")
            let old = USBDevice(id: 5, product: 0x10A8, revision: 0x0521), home = Home(goals: [.xbox360]), start = Date(); home.dongleDone = true
            _ = home.refresh(at: start, scan: { [old] }); check(home.dongleDone, "it may still be starting"); _ = home.refresh(at: start + 10, scan: { [old] }); check(!home.dongleDone, "it stays the usual one")
        }
        do { // Which step is open.
            let steps = Home(goals: [.xbox360])
            func open(_ dongle: Bool, _ pad: Bool) -> Int { steps.opened(dongle: dongle, pad: pad) }
            check(open(false, false) == 1 && open(true, false) == 2 && open(true, true) == 0 && open(false, true) == 1, "the first unfinished step")
            steps.openStep = 2; check(open(false, false) == 2 && open(false, true) == 1 && open(true, true) == 0, "a finished controller does not open")
            steps.openStep = 1; check(open(false, true) == 1 && open(true, false) == 2 && open(true, true) == 0, "nor a finished dongle")
            steps.openStep = 0; check(open(false, false) == 0, "closed by the user"); steps.openStep = 3; check(open(true, true) == 3, "the options")
            steps.toggle(.xbox360); steps.toggle(.ios); check(open(false, false) == 2 && open(false, true) == 0, "the controller alone")
        }
        do { // A finished step is finished only while the dongle is there.
            let live = Home(goals: [.xbox360]), start = Date(); live.dongleDone = true
            _ = live.refresh(at: start, scan: { [xbox] }); _ = live.refresh(at: start + 3, scan: { [] }); check(live.dongleDone, "a reconnect is not an unplug")
            _ = live.refresh(at: start + 3.5, scan: { [xbox] }); _ = live.refresh(at: start + 5, scan: { [pad] }); check(live.dongleDone, "still a gap")
            _ = live.refresh(at: start + 8, scan: { [pad] }); check(!live.dongleDone && !live.converted, "unplugged: back to the start")
            _ = live.refresh(at: start + 9, scan: { [xbox] }); check(live.converted, "plugged in: recognised again")
        }
        choice.toggle(.xbox360); check(choice.goals == [.xbox360], "a new choice ends going back")
        choice.toggle(.xbox360); check(choice.goals.isEmpty, "nothing ticked")
        choice.soldAsWuchang = false; check(choice.wish == .new && choice.firmware == .wuchang, "a console first")
        func sold(_ devices: [USBDevice], copy: Bool = true, file: Bool = true, wuchang: Bool = false, _ goal: Goal = .factory) -> Home {
            let home = Home(goals: [goal], devices: devices, hasCopy: copy, hasFirmware: true, hasRetail: file, hasWuchang: true, open: true); home.soldAsWuchang = wuchang; return home
        }
        let shop = USBDevice(id: 8, product: 0x109C, revision: 0x0152)
        // The number of a dongle is only its colour. The revision tells the firmware.
        for number in Numbers.known.values.map(\.dongle) {
            let own = USBDevice(id: 9, product: number, revision: 0x0521), early = USBDevice(id: 9, product: number, revision: 0x0519), ordinary = USBDevice(id: 9, product: number, revision: 0x0152)
            check(own.usualDongle && !own.retailDongle && own.otherDongle == nil && early.usualDongle, "a coloured dongle \(number)")
            check(!ordinary.usualDongle && ordinary.retailDongle && sold([ordinary]).receiver == nil && sold([ordinary]).retailDongle == ordinary, "the same with 1.5.2 \(number)")
            check(sold([own], .xbox360).obstacle == nil && sold([own], .xbox360).receiver == own && sold([ordinary], .xbox360).obstacle == nil && sold([ordinary], copy: false, .xbox360).obstacle == nil, "can be written \(number)")
            check(Edition.of([own])?.kind == .wuchang && Edition.of([own])?.dongle == true && Edition.of([ordinary])?.kind == .pro, "named \(number)")
        }
        // A dongle that is set up for Series is not written again. 5.1.9 may be the Xbox 360 variant.
        for own in [usual, USBDevice(id: 9, product: 0x1004, revision: 0x0521)] { check(sold([own], .series).seriesReady && !sold([own], .xbox360).seriesReady && !sold([own]).seriesReady, "ready for Series") }
        for other in [early, USBDevice(id: 9, product: 0x10A9, revision: 0x0519), USBDevice(id: 9, product: 0x1004, revision: 0x0152)] { check(!sold([other], .series).seriesReady, "not ready for Series: \(other)") }
        for strange in [USBDevice(id: 9, product: 0x1004, revision: 0x0301), USBDevice(id: 9, product: 0x1004, revision: nil), USBDevice(id: 9, product: 0x105E, revision: 0x0521), USBDevice(id: 9, product: 0x109C, revision: 0x0613), USBDevice(id: 9, product: 0x1003, revision: 0x0544)] {
            check(!strange.usualDongle && !strange.retailDongle && sold([strange]).receiver == nil, "not a dongle to write: \(strange)")
        }
        check(sold([usual]).wish == .retail && sold([usual]).obstacle == nil && sold([usual], wuchang: true).wish == .old, "which set was bought")
        check(sold([usual], copy: false).obstacle == nil && sold([usual], copy: false, wuchang: true).wish == .new && sold([usual], copy: false, wuchang: true).firmware == .wuchang && sold([usual], file: false).obstacle != nil && sold([usual], file: false, wuchang: true).obstacle == nil, "files for the retail firmware")
        check(sold([shop]).retailDongle == shop && !sold([shop]).quick && sold([shop], .xbox360).obstacle == nil && sold([shop], .series).obstacle == nil, "back from the retail firmware")
        check(sold([shop], copy: false, .xbox360).obstacle == nil && sold([shop, usual], .xbox360).obstacle != nil, "an ordinary dongle, and never two at once")
        UserDefaults.standard.removeObject(forKey: "soldAsWuchang")
        check(Home(goals: [.factory], devices: [], hasCopy: true, hasFirmware: true, hasRetail: true, open: true).obstacle == nil && Home(goals: [.factory], devices: [], hasCopy: false, hasFirmware: true, open: true).obstacle != nil, "going back needs a firmware file")
        func state(_ goal: Goal, _ devices: [USBDevice], copy: Bool = true, file: Bool = true, open: Bool = true) -> Home {
            Home(goals: [goal], devices: devices, hasCopy: copy, hasFirmware: file, hasWuchang: file, open: open)
        }
        check(state(.xbox360, [usual]).obstacle == nil, "ready to set up")
        check(state(.series, []).obstacle == nil && state(.series, [xbox]).obstacle == nil, "the way back may wait for the receiver")
        for (name, blocked) in [("locked", state(.xbox360, [usual], open: false)), ("locked back", state(.series, [usual], open: false)), ("no file back", state(.series, [xbox], file: false)),
                                ("no file", state(.xbox360, [usual], file: false)), ("nothing", state(.xbox360, [])),
                                ("already", state(.xbox360, [xbox])), ("same version", state(.xbox360, [early])), ("two devices", state(.xbox360, [usual, pad])), ("the controller", state(.xbox360, [pad]))] {
            check(blocked.obstacle != nil, "refused: \(name)")
        }
        for id in [0x105E, 0x109C] as [UInt16] {
            let other = USBDevice(id: 9, product: id, revision: 0x0613)
            for goal in [Goal.xbox360, .series] {
                check(state(goal, [other]).obstacle != nil && state(goal, [other], open: false).obstacle != nil && state(goal, [usual, other]).obstacle != nil, "another edition refused")
                check(state(goal, [other]).receiver == nil && !state(goal, [other]).converted, "never taken for a Wuchang one")
            }
        }
        check(state(.series, [early]).quick && state(.series, []).quick && !state(.series, [usual]).quick, "quick way back")
        let junk = FileManager.default.temporaryDirectory.appendingPathComponent("2bytes-junk-\(getpid())"); defer { try? FileManager.default.removeItem(at: junk) }
        for size in [0, 100, 0x80000] {
            try Data(count: size).write(to: junk)
            do { try ReceiverJob.add(junk); fatalError("FAIL: junk accepted") } catch ReceiverJob.Failure.file {}
        }
        // A failed scan is not an unplugged dongle, and a reconnecting one is still there.
        struct Broken: Error {}
        let live = Home(goals: [.xbox360]), start = Date()
        check(live.refresh(at: start, scan: { [usual] }) && live.receiver == usual && !live.empty, "found")
        check(!live.refresh(at: start, scan: { throw Broken() }) && live.receiver == usual && !live.empty, "a failed scan changes nothing")
        check(live.refresh(at: start, scan: { [] }) && live.receiver == nil && live.empty, "gone at once")
        _ = live.refresh(at: start, scan: { [xbox] })
        check(live.refresh(at: start + 1, scan: { [] }) && live.converted && live.empty, "a short gap is not shown")
        _ = live.refresh(at: start + 3, scan: { [] }); check(live.converted, "still a gap")
        _ = live.refresh(at: start + 4.1, scan: { [] }); check(!live.converted, "really gone")

        // The controller behind a dongle in Xbox 360 mode shows itself by its first press.
        check(!PadListener.isInput([0x00, 0x14] + [UInt8](repeating: 0, count: 18)) && !PadListener.isInput([0x01, 0x03, 0x02]) && !PadListener.isInput([]), "an empty report is not a controller")
        check(PadListener.isInput([0x00, 0x14, 0x00, 0x10] + [UInt8](repeating: 0, count: 16)) && PadListener.isInput([0, 0x14, 0, 0, 0, 0, 0x12, 0, 0x82, 0] + [UInt8](repeating: 0, count: 10)), "a button and a stick")
        let pair = Home(goals: [.xbox360])
        _ = pair.refresh(at: start, scan: { [xbox] }); check(pair.edition?.controller == false, "the dongle alone")
        pair.heard(at: start); check(pair.edition?.controller == true && pair.edition?.dongle == true, "dongle and controller")
        _ = pair.refresh(at: start + 1, scan: { [] }); _ = pair.refresh(at: start + 2, scan: { [USBDevice(id: 77, product: 0x10A9, revision: 0x0519)] })
        check(pair.linked, "kept while the dongle reconnects")
        _ = pair.refresh(at: start + 601, scan: { [xbox] }); check(!pair.linked, "silence for ten minutes")
        pair.heard(at: start + 602); _ = pair.refresh(at: start + 603, scan: { [usual] }); check(!pair.linked, "another mode")
        pair.heard(at: start + 604); check(!pair.linked, "a late answer does not count")

        func set(_ devices: (UInt16, UInt16)...) -> Edition? { Edition.of(devices.enumerated().map { USBDevice(id: UInt64($0.offset), product: $0.element.0, revision: $0.element.1) }) }
        for (found, cover, dongle, controller) in [(set((0x10A8, 0x0521)), "WuchangFallenFeathers", true, false), (set((0x10A9, 0x0519)), "WuchangFallenFeathers", true, false),
            (set((0x10A7, 0x0544)), "WuchangFallenFeathers", false, true), (set((0x10A9, 0x0519), (0x10A7, 0x0544)), "WuchangFallenFeathers", true, true), (set((0x1022, 0x0521)), "WuchangFallenFeathers", true, true),
            (set((0x1022, 0x0544)), "WuchangFallenFeathers", false, true), (set((0x105E, 0x0613)), "ZZZ", true, false), (set((0x105D, 0x0637)), "ZZZ", false, true),
            (set((0x109C, 0x0152)), "White", true, false), (set((0x109C, 0x0152), (0x109B, 0x0244)), "Black", true, true)] as [(Edition?, String, Bool, Bool)] {
            check(found?.cover == cover && found?.dongle == dongle && found?.controller == controller, "edition \(cover) \(dongle) \(controller): \(String(describing: found))")
        }
        // A changed controller tells its colour for a second, then takes the common number.
        UserDefaults.standard.removeObject(forKey: "colour")
        let painted = Home(goals: [.xbox360]), common = USBDevice(id: 5, product: 0x1022, revision: 0x0544)
        check(painted.colour == nil && set((0x1003, 0x0544))?.kind == .wuchang && set((0x1003, 0x0244))?.kind == .pro, "the revision tells the firmware")
        _ = painted.refresh(at: start, scan: { [common] }); check(painted.edition?.cover == "WuchangFallenFeathers", "no colour seen yet")
        painted.glance(scan: { [USBDevice(id: 4, product: 0x1003, revision: 0x0544)] }); painted.glance(scan: { [common] }); painted.glance(scan: { [] })
        check(painted.edition?.cover == "White" && painted.edition?.controller == true && painted.edition?.cable == true, "white on the cable")
        _ = painted.refresh(at: start + 1, scan: { [xbox] }); check(painted.edition?.cover == "White" && painted.edition?.dongle == true && painted.edition?.controller == false, "white with the dongle alone")
        painted.heard(at: start + 1); check(painted.edition?.cover == "White" && painted.edition?.controller == true, "white through the dongle")
        check(Home(goals: []).colour == "White", "the colour is remembered")
        _ = painted.refresh(at: start + 9, scan: { [USBDevice(id: 6, product: 0x105E, revision: 0x0613)] }); check(painted.edition?.cover == "ZZZ", "another edition keeps its look")
        _ = painted.refresh(at: start + 10, scan: { [USBDevice(id: 7, product: 0x10A7, revision: 0x0544)] }); check(painted.edition?.cover == "WuchangFallenFeathers", "back to Wuchang")
        UserDefaults.standard.removeObject(forKey: "colour")
        check(set((0x10A7, 0x0544))?.cable == true && set((0x10A9, 0x0519), (0x10A7, 0x0544))?.cable == true && set((0x1022, 0x0521))?.cable == false && set((0x10A9, 0x0519))?.withController.cable == false, "on the cable")
        check(set() == nil && set((0x1234, 0x0100)) == nil, "unknown devices")

        // Journals carry neither firmware nor what the session key is made of.
        let packet = (0..<64).map { UInt8($0 + 0xA0 & 0xFF) }
        check(USBGipLink.summary(packet) == "A0A1A2A3A4A5A6A7A8A9AAAB 64", "packet summary: \(USBGipLink.summary(packet))")
        check(GipRequest.program(address: 0x2B00, bytes: [0xDE, 0xAD]).summary.hasPrefix("write 0x02B00 2 crc ") && !GipRequest.program(address: 0x2B00, bytes: [0xDE, 0xAD]).summary.contains("DEAD"), "write summary")
        check(GipRequest.handshake(nonce: Array(repeating: 0xAB, count: 16)).summary == "handshake", "handshake summary")
        check(ReceiverJob.settling >= 1_000_000 && ReceiverJob.settling <= 1_200_000, "the whole way back fits into 2.4 seconds")
        check(ReceiverSwitch.Stage.allCases.filter { !ReceiverJob.headerOnly($0) } == [.add, .restore] && ReceiverJob.headerOnly(nil), "the way back may touch only the header")

        russian = false; defer { russian = true }
        let errors: [Error] = [GipSession.Failure.noReply, USBGipLink.Failure.closed, ReceiverJob.Failure.locked, ReceiverJob.Failure.file, ReceiverJob.Failure.edition, ReceiverJob.Failure.layout, ReceiverJob.Failure.busy, ReceiverUpdate.Failure.loader]
            + ([.copy, .otherDevice(1), .running, .stopped, .spread(1), .mismatch(1), .cleared, .unsure, .missed] as [ReceiverSwitch.Failure])
        let texts = errors.flatMap { [$0.localizedDescription, ReceiverSwitch.advice(after: $0, started: true), ReceiverSwitch.advice(after: $0, started: false)] }
            + [state(.xbox360, [xbox]), state(.xbox360, [early]), state(.xbox360, []), state(.series, [], open: false), state(.series, [USBDevice(id: 9, product: 0x105E, revision: 0x0613)])].compactMap(\.obstacle) + Goal.allCases.flatMap { [$0.link, $0.detail] }
        for text in texts { check(!text.unicodeScalars.contains { (0x400...0x4FF).contains($0.value) }, "English: \(text)") }
    }

    /// Files and whole stages, as the window runs them, in a temporary folder.
    @MainActor static func jobs(_ original: [UInt8], _ new: ReceiverImage, _ xbox: ReceiverImage, _ old: ReceiverImage) throws {
        let files = FileManager.default, folder = files.temporaryDirectory.appendingPathComponent("2bytes-jobs-\(getpid())")
        try files.createDirectory(at: folder, withIntermediateDirectories: true); defer { try? files.removeItem(at: folder) }
        let mine = folder.appendingPathComponent("mine"), given = folder.appendingPathComponent("given.bin")
        func give(_ bytes: [UInt8]) throws -> URL { try Data(bytes).write(to: given); try ReceiverJob.add(given, to: mine); return ReceiverJob.saved(in: mine)! }
        func refused(_ wanted: ReceiverJob.Failure, _ name: String, _ body: () throws -> Void) {
            do { try body(); fatalError("FAIL: accepted: \(name)") } catch let error as ReceiverJob.Failure { check(error == wanted, "\(name): \(error)") } catch { fatalError("FAIL: \(name): \(error)") }
        }
        // Copies of a Wuchang dongle, which differ only in the settings.
        var first = SwitchTests.memory(new, in: .second), second = first
        first[0x7D000] = 1; second[0x7D000] = 2
        let one = try give(first), two = try give(second)
        check(one.lastPathComponent != two.lastPathComponent, "two copies")
        check(try give(first).lastPathComponent == one.lastPathComponent, "the copy added last is used")
        let mode = try files.attributesOfItem(atPath: one.path)[.posixPermissions] as? Int
        check(mode == 0o600, "private file")
        var rotten = first; rotten[0x7D001] ^= 1
        try Data(rotten).write(to: one)
        check(ReceiverJob.saved(in: mine)?.lastPathComponent == two.lastPathComponent, "a damaged copy is not chosen")
        // The copy inside a private build fills an empty folder and never replaces another copy.
        let fresh = mine.appendingPathComponent("fresh"), chosen = ReceiverJob.saved(in: mine)
        ReceiverJob.restoreCopy(to: fresh, from: nil); check(ReceiverJob.saved(in: fresh) == nil, "a public build has none")
        ReceiverJob.restoreCopy(to: fresh, from: mine); check(try Data(contentsOf: ReceiverJob.saved(in: fresh)!) == Data(contentsOf: two), "the copy from the app")
        ReceiverJob.restoreCopy(to: mine, from: fresh); check(ReceiverJob.saved(in: mine) == chosen, "the owner's copy stays")
        check(try give(first).lastPathComponent == one.lastPathComponent, "a damaged copy can be replaced")
        refused(.layout, "first half") { _ = try give(SwitchTests.memory(new, in: .first)) }
        if old.identity.product != "JS_3103_U_DG" { refused(.edition, "another edition") { _ = try give(SwitchTests.memory(old, in: .second)) } }

        let dongle = USBDevice(id: 5, product: 0x10A8, revision: 0x0521)
        var scans = 0
        func job(_ copy: URL, _ devices: [USBDevice], allowed: Set<ReceiverSwitch.Stage> = Set(ReceiverSwitch.Stage.allCases)) -> ReceiverJob {
            var job = ReceiverJob(copy: copy)
            job.folder = folder
            check(job.allowed.isEmpty, "locked unless a test opens it")
            job.allowed = allowed; job.scan = { scans += 1; return devices }
            job.firmwareImage = { $0 == .xbox360 ? xbox : new }; job.connect = { _, _, _ in device.relink(); return device }
            return job
        }
        device = FakeReceiver(original)
        let copy = folder.appendingPathComponent("JS_3103_U_DG-test-\(Codec.sha256(original).prefix(8)).bin"), wrong = folder.appendingPathComponent("JS_3103_U_DG-test-00000000.bin")
        try Data(original).write(to: copy); try Data(original).write(to: wrong)
        for stage in ReceiverSwitch.Stage.allCases { refused(.locked, "locked \(stage)") { try job(copy, [dongle], allowed: []).run(stage) { _ in } } }
        refused(.copy, "changed copy") { try job(wrong, [dongle]).run(.add, edition: .xbox360) { _ in } }
        check(scans == 0, "refused before USB")
        for (name, devices) in [("nothing", []), ("two", [dongle, dongle]), ("a controller", [USBDevice(id: 6, product: 0x10A7, revision: nil)]), ("another dongle", [USBDevice(id: 6, product: 0x109C, revision: nil)])] {
            refused(.device, name) { try job(copy, devices).run(.add, edition: .xbox360) { _ in } }
        }
        let lock = open(folder.appendingPathComponent("dongle.lock").path, O_RDWR); check(lock >= 0 && flock(lock, LOCK_EX | LOCK_NB) == 0, "the lock is free after a refusal")
        refused(.busy, "another window") { try job(copy, [dongle]).run(.add, edition: .xbox360) { _ in } }
        close(lock)
        check(device.changes == 0, "nothing written when refused")

        // A wrong bit in the body: the header is never sent.
        device.faultAt = 1500 // The first 968 changes erase.
        do { try job(copy, [dongle]).run(.add, edition: .xbox360) { _ in }; fatalError("FAIL: wrong bit accepted") } catch {}
        check(!device.ops.contains { $0.hasPrefix("write \(0x2B00) ") }, "no header after a wrong body")

        device = FakeReceiver(original)
        try job(copy, [dongle]).run(.add, edition: .xbox360) { _ in }
        check(FakeReceiver.complete(device.flash, .first), "written")
        device.replug()
        try job(copy, [USBDevice(id: 7, product: 0x10A8, revision: 0x0519)]).run(.quickUndo) { _ in }
        check(!FakeReceiver.complete(device.flash, .first), "quickly undone"); device.replug()
        try job(copy, [dongle]).run(.restore, edition: .xbox360) { _ in }
        check(device.flash == original, "the original memory again")
        let journals = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "log" }
        let text = try journals.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        check(text.contains("-> write 0x02B00 256 crc") && text.contains("-> checksum"), "the journal names the requests")
        check(text.split(separator: "\n").allSatisfy { $0.count < 160 }, "no firmware in the journal")
    }

    /// The firmware of an ordinary G7 Pro on a Wuchang dongle: from every program, and on to every other.
    @MainActor static func retail(_ own: ReceiverImage, _ xbox: ReceiverImage, _ sold: ReceiverImage) async throws {
        let original = SwitchTests.memory(own, in: .second), timing = GipSession.Timing(acknowledgement: 5, reply: 5, frameAttempts: 1, requestAttempts: 1)
        var stages: [String] = []
        let window = ReceiverFlow { stage, edition, report in
            sent.append(stage?.rawValue ?? "check")
            if stage == .quickUndo {
                try ReceiverSwitch.quickUndo(bases: [ReceiverBase(copy: original, program: ReceiverImage(copy: original))], new: xbox, timing: timing, next: { device.relink(); return device }, report: report)
                return nil
            }
            device.relink()
            let session = GipSession(link: device, timing: timing); try session.open()
            let work = try ReceiverSwitch(copy: original, new: edition == .factory ? sold : xbox, session: session, permit: .firstArea(device, headerOnly: ReceiverJob.headerOnly(stage)))
            guard let stage else { return try work.state() }
            try work.run(stage, report: report); return nil
        }
        /// Replugs whenever the window asks. `mode`: what the new program looks like on USB.
        func go(_ wish: ReceiverFlow.Wish, quick: Bool = false, replacing: Bool = false, _ name: String) async throws {
            sent = []; window.finish(); window.start(wish, .xbox360, on: plugged, quick: quick, replacing: replacing); try await settle(window)
            for _ in 0..<4 where window.phase == .unplug {
                let now = Date()
                window.refreshed(receiver: nil, empty: true, at: now); window.refreshed(receiver: nil, empty: true, at: now + 2)
                check(window.phase == .plug, "\(name): asked to plug in")
                device.replug(); plugged += 1
                window.refreshed(receiver: plugged, empty: false, at: now + 3)
                if window.phase == .plug { window.refreshed(receiver: nil, xbox360: true, empty: false, at: now + 4) }
                try await settle(window)
            }
            guard case .done = window.phase else { fatalError("FAIL: \(name): \(window.phase) \(sent)") }
            stages = sent
            check(FakeReceiver.complete(device.flash, .second), "\(name): the way back is intact")
            check(device.flash[..<0x2B00] == original[..<0x2B00] && device.flash[0x40500...] == original[0x40500...], "\(name): only the first area changes")
        }
        func holds(_ image: ReceiverImage) -> Bool { Array(device.flash[0x2B00..<0x2B00 + image.program.count]) == image.program }
        device = FakeReceiver(original)
        try await go(.retail, "from the usual one"); check(holds(sold) && stages == ["check", "add", "check"], "retail: \(stages)")
        try await go(.retail, "again"); check(holds(sold) && stages == ["check"], "already retail: \(stages)")
        try await go(.new, replacing: true, "to Xbox 360"); check(holds(xbox) && stages == ["check", "undo", "check", "add"], "retail to Xbox 360: \(stages)")
        try await go(.retail, quick: true, "from Xbox 360"); check(holds(sold) && stages == ["quick-undo", "check", "add", "check"], "Xbox 360 to retail: \(stages)")
        try await go(.old, "to the copy"); check(device.flash == original && stages.last == "restore", "retail to the copy: \(stages)")

        // Seen in a mode that cannot be asked: its version is the proof.
        window.finish(); window.start(.retail, on: plugged); try await settle(window)
        let now = Date()
        window.refreshed(receiver: nil, retail: true, empty: false, at: now); check(window.phase == .unplug, "the version proves nothing before a replug")
        window.refreshed(receiver: nil, empty: true, at: now); window.refreshed(receiver: nil, empty: true, at: now + 2)
        window.refreshed(receiver: nil, retail: true, empty: false, at: now + 3)
        guard case .done(let text) = window.phase, text.contains("1.5.2") else { fatalError("FAIL: retail version ignored: \(window.phase)") }

        // An interrupted write leaves the owner's program running, and it can be repeated.
        for cut in [1, 500, 968, 969, 1500, 1900] {
            device = FakeReceiver(original); device.cutAt = cut
            window.finish(); window.start(.retail, on: plugged); try await settle(window)
            guard case .failed = window.phase else { fatalError("FAIL: cut \(cut) ignored: \(window.phase)") }
            check(FakeReceiver.complete(device.flash, .second) && !FakeReceiver.complete(device.flash, .first), "the owner's program runs after \(cut)")
            device = FakeReceiver(device.flash)
            try await go(.retail, "repeat after \(cut)"); check(holds(sold), "repeated after \(cut)")
        }
        window.finish(); sent = []
    }

    @MainActor static func main() async throws {
        if CommandLine.arguments[2] == "window" { try home() }
        guard CommandLine.arguments[1] != "" else { return print("Dongle: the window is checked, the receiver is not: no firmware files") }
        russian = true // The steps below compare the Russian texts.
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        if CommandLine.arguments[2].hasPrefix("any") { return try await AnyDongleTests.run(folder, choices: CommandLine.arguments[2] == "any-choices") }
        if CommandLine.arguments[2] != "window" { return try SwitchTests.run(folder, CommandLine.arguments[2]) }
        let new = try ReceiverImage.Bundled.wuchang.image(in: folder), xbox = try ReceiverImage.Bundled.xbox360.image(in: folder), old = try ReceiverImage.Bundled.factory.image(in: folder)
        var copy = [UInt8](repeating: 0xFF, count: 0x80000)
        copy.replaceSubrange(0..<0x2B00, with: old.mainLoader)
        copy.replaceSubrange(0x40500..<0x40500 + old.program.count, with: old.program)
        copy.replaceSubrange(0x2B00..<0x2B20, with: [UInt8](repeating: 0, count: 32))
        let original = copy
        try jobs(original, new, xbox, old)
        func flow() -> ReceiverFlow {
            ReceiverFlow { stage, edition, report in
                sent.append(stage?.rawValue ?? "check")
                if stage == .quickUndo {
                    return try { () throws -> ReceiverSwitch.State? in
                        var tries = 3
                        try ReceiverSwitch.quickUndo(bases: [ReceiverBase(copy: original, program: ReceiverImage(copy: original))], new: xbox, timing: .init(acknowledgement: 5, reply: 5, frameAttempts: 1, requestAttempts: 1), next: {
                            guard tries > 0 else { return nil }
                            tries -= 1
                            device = FakeReceiver(device.flash); device.requestLimit = tries > 0 || missed ? 2 : 7
                            return device
                        }, report: report)
                        return nil
                    }()
                }
                device.relink()
                let session = GipSession(link: device, timing: .init(acknowledgement: 5, reply: 5, frameAttempts: 1, requestAttempts: 1))
                try session.open()
                let work = try ReceiverSwitch(copy: original, new: edition == .xbox360 ? xbox : new, session: session, permit: .firstArea(device, headerOnly: stage == .undo))
                guard let stage else { return try work.state() }
                try work.run(stage, report: report)
                return nil
            }
        }

        try await retail(new, xbox, old)

        // There and back.
        device = FakeReceiver(original)
        let window = flow()
        window.start(.new, on: plugged)
        check(window.busy, "busy at once")
        window.start(.old, on: plugged) // A second click changes nothing.
        try await settle(window); try await replug(window)
        check(window.phase == .done("Готово. На донгле работает нужная прошивка."), "new program: \(window.phase)")
        window.finish(); window.start(.old, on: plugged)
        try await settle(window); try await replug(window)
        check(window.phase == .done("Готово. Донгл снова как в копии.") && device.flash == original, "back: \(window.phase)")
        check(sent == ["add", "check", "check", "undo", "check", "restore"], "stages: \(sent)")
        window.finish(); window.start(.old, on: plugged); try await settle(window)
        check(window.phase == .done("Готово. Донгл снова как в копии.") && sent.suffix(1) == ["check"], "nothing left to undo")

        // The way back works from the window although the new program or a gap is damaged.
        device = FakeReceiver(original)
        window.finish(); window.start(.new, on: plugged); try await settle(window); try await replug(window)
        device.mode = 1; device.flash[0x20000] ^= 1
        window.finish(); window.start(.old, on: plugged); try await settle(window); try await replug(window)
        check(window.phase == .done("Готово. Донгл снова как в копии.") && device.flash == original, "back from damage: \(window.phase)")

        // Interrupted at the header page: go back without unplugging.
        device = FakeReceiver(original); device.cutAt = 1938; device.torn = 2
        window.finish(); window.start(.new, on: plugged); try await settle(window)
        guard case .failed(_, let wait) = window.phase else { fatalError("FAIL: late cut ignored") }
        check(wait.hasPrefix("НЕ ВЫНИМАЙТЕ") && FakeReceiver.complete(device.flash, .first), "advice at the header: \(wait)")
        window.finish(); sent = []; window.start(.old, on: nil, quick: true)
        guard case .failed(_, let unseen) = window.phase else { fatalError("FAIL: a hidden dongle leads to a replug: \(window.phase)") }
        check(unseen.hasPrefix("НЕ ВЫНИМАЙТЕ") && sent.isEmpty, "not seen, not replugged")
        window.finish(); window.start(.old, on: plugged); try await settle(window) // The link is still dead.
        guard case .failed(_, let again) = window.phase else { fatalError("FAIL: dead link ignored") }
        check(again.hasPrefix("НЕ ВЫНИМАЙТЕ"), "the warning stays: \(again)")
        let still = FakeReceiver(device.flash); still.mode = 2; device = still
        window.finish(); window.start(.old, on: plugged); try await settle(window)
        check(window.phase == .done("Готово. Донгл снова как в копии.") && device.flash == original, "back without a replug: \(window.phase)")

        // The receiver keeps starting its old program.
        device = FakeReceiver(original); device.mode = 2
        window.finish(); window.start(.new, on: plugged); try await settle(window)
        device.mode = 1 // Toggled back to 2 by the replug.
        try await replug(window)
        if case .failed(let text, let advice) = window.phase { check(text == "Новая прошивка записана, но донгл запустил прежнюю." && advice.contains("исправен"), "old program kept") } else { fatalError("FAIL: called a success: \(window.phase)") }

        // An interrupted write.
        device = FakeReceiver(original); device.cutAt = 500
        window.finish(); window.start(.new, on: plugged); try await settle(window)
        guard case .failed(_, let advice) = window.phase else { fatalError("FAIL: cut ignored") }
        check(advice.contains("Прежняя прошивка цела"), "advice after a cut")
        // Refused before writing.
        var other = original; other[0x50000] ^= 1
        device = FakeReceiver(other)
        window.finish(); window.start(.new, on: plugged); try await settle(window)
        guard case .failed(_, let harmless) = window.phase else { fatalError("FAIL: other receiver accepted") }
        check(harmless.contains("ничего не записано") && device.changes == 0, "advice before writing")

        // Xbox 360: the new USB mode is the proof that it runs, and the way back is caught.
        device = FakeReceiver(original); sent = []
        window.finish(); window.start(.new, .xbox360, on: plugged); try await settle(window)
        check(window.phase == .unplug, "written: \(window.phase)")
        let now = Date()
        window.refreshed(receiver: nil, empty: true, at: now); window.refreshed(receiver: nil, empty: true, at: now + 2)
        check(window.phase == .plug, "asked to plug in")
        device.replug(); plugged += 1
        window.refreshed(receiver: plugged, empty: false, at: now + 4)
        check(window.phase == .plug && sent == ["add"], "waits for the new mode")
        window.refreshed(receiver: nil, xbox360: true, empty: false, at: now + 6)
        guard case .done(let text) = window.phase, text.contains("Xbox 360") else { fatalError("FAIL: new mode ignored: \(window.phase)") }
        window.finish(); window.start(.new, .xbox360, on: nil, quick: true)
        check(window.phase == .ready, "nothing is written without a connection")
        window.start(.old, .xbox360, on: nil, quick: true); try await settle(window)
        // Still plugged in and in the other mode, then really unplugged. The window never saw the caught connection.
        check(window.phase == .unplug, "caught: \(window.phase)")
        let caught = Date()
        window.refreshed(receiver: nil, xbox360: true, empty: false, at: caught); window.refreshed(receiver: nil, xbox360: true, empty: false, at: caught + 5)
        check(window.phase == .unplug, "still plugged in")
        window.refreshed(receiver: nil, empty: true, at: caught + 6); window.refreshed(receiver: nil, empty: true, at: caught + 8)
        device.requestLimit = .max; device.replug(); plugged += 1
        window.refreshed(receiver: plugged, empty: false, at: caught + 10); try await settle(window)
        check(window.phase == .done("Готово. Донгл снова как в копии.") && device.flash == original, "back from Xbox 360: \(window.phase)")
        check(sent == ["add", "quick-undo", "check", "restore"], "Xbox 360 stages: \(sent)")

        // It stays in the usual mode: checked after eight seconds, and undone the usual way,
        // whichever variant is selected.
        for edition in [ReceiverImage.Bundled.xbox360, .wuchang] {
            device = FakeReceiver(original)
            window.finish(); window.start(.new, .xbox360, on: plugged); try await settle(window)
            let later = Date()
            window.refreshed(receiver: nil, empty: true, at: later); window.refreshed(receiver: nil, empty: true, at: later + 2)
            device.replug(); plugged += 1
            window.refreshed(receiver: plugged, empty: false, at: later + 4); window.refreshed(receiver: plugged, empty: false, at: later + 11)
            check(window.phase == .plug, "not yet")
            window.refreshed(receiver: plugged, empty: false, at: later + 12); try await settle(window)
            check(window.phase == .done("Готово. На донгле работает нужная прошивка."), "checked: \(window.phase)")
            window.finish(); window.start(.old, edition, on: plugged); try await settle(window); try await replug(window)
            check(window.phase == .done("Готово. Донгл снова как в копии.") && device.flash == original, "back: \(window.phase)")
        }
        // It answers for a moment only: the write is not called a failure.
        func changing() async throws {
            for _ in 0..<5000 { if case .working(let now) = window.phase, now.contains("режим Xbox 360") { return }; try await Task.sleep(for: .milliseconds(1)) }
            fatalError("FAIL: a warning instead of waiting: \(window.phase)")
        }
        device = FakeReceiver(original)
        window.finish(); window.start(.new, .xbox360, on: plugged); try await settle(window)
        let soon = Date()
        window.refreshed(receiver: nil, empty: true, at: soon); window.refreshed(receiver: nil, empty: true, at: soon + 2)
        device.replug(); plugged += 1; device.requestLimit = 7
        window.refreshed(receiver: plugged, empty: false, at: soon + 4); window.refreshed(receiver: plugged, empty: false, at: soon + 12); try await changing()
        let gone = Date()
        func calm(_ seconds: Double) { window.refreshed(receiver: nil, empty: false, at: gone + seconds); if case .working = window.phase {} else { fatalError("FAIL: no alarm yet: \(window.phase)") } }
        calm(1); calm(13)
        window.refreshed(receiver: nil, empty: false, at: gone + 17)
        guard case .failed(_, let written) = window.phase else { fatalError("FAIL: short check ignored: \(window.phase)") }
        check(written.hasPrefix("Новая прошивка уже записана"), "advice after a short check: \(written)")
        window.refreshed(receiver: nil, xbox360: true, empty: false, at: gone + 18)
        guard case .done(let late) = window.phase, late.contains("Xbox 360") else { fatalError("FAIL: the late change of mode is ignored: \(window.phase)") }
        // As on the real dongle: it changes its mode during the check, and no warning is shown at all.
        device = FakeReceiver(original)
        window.finish(); window.start(.new, .xbox360, on: plugged); try await settle(window)
        let real = Date()
        window.refreshed(receiver: nil, empty: true, at: real); window.refreshed(receiver: nil, empty: true, at: real + 2)
        device.replug(); plugged += 1; device.requestLimit = 7
        window.refreshed(receiver: plugged, empty: false, at: real + 4); window.refreshed(receiver: plugged, empty: false, at: real + 12)
        try await changing()
        window.refreshed(receiver: nil, xbox360: true, empty: false)
        guard case .done = window.phase else { fatalError("FAIL: not done: \(window.phase)") }
        sent = []; window.finish(); window.start(.old, .xbox360, on: plugged, quick: true); try await settle(window)
        check(window.phase == .unplug && sent == ["quick-undo"], "straight to the quick way back")
        window.finish(); check(window.phase == .ready, "the replug can be left")

        // Never caught: nothing changed.
        device = FakeReceiver(original)
        window.finish(); window.start(.new, .xbox360, on: plugged); try await settle(window)
        let kept = device.flash; missed = true
        let retry = flow()
        retry.start(.old, .xbox360, on: nil, quick: true); try await settle(retry)
        guard case .failed(_, let calm) = retry.phase else { fatalError("FAIL: missed ignored") }
        check(calm.contains("цела") && device.flash == kept, "advice after a miss: \(calm)")
        print("Receiver window: all steps passed")
    }
}
