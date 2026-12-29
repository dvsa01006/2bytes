import Foundation

/// Dongles nobody has a copy of, through the window's own decisions and the real job, on a simulated receiver.
@MainActor
struct AnyDongleTests {
    static var passed = 0
    static func check(_ ok: Bool, _ name: String) { guard ok else { fatalError("FAIL: \(name)") }; passed += 1 }
    nonisolated(unsafe) static var device = FakeReceiver([])
    nonisolated(unsafe) static var plug: UInt64 = 1
    nonisolated(unsafe) static var stages: [String] = []
    /// The owner's copy on this Mac.
    nonisolated(unsafe) static var copy: URL?

    /// A program no file is known for, with correct checksums.
    static func unknown(_ program: [UInt8]) -> [UInt8] {
        var bytes = program, plain = GipCodec.scramble(Array(program[..<32]), key: 0xFFFF)
        bytes[0x8000] ^= 0x5A
        let length = Int(GipCodec.u32(plain, 8))
        plain.replaceSubrange(4..<8, with: GipCodec.le(UInt32(FlashCRC.of(bytes[32..<32 + length]))))
        plain.replaceSubrange(0..<2, with: GipCodec.le(GipCodec.crc16(plain[2...])))
        bytes.replaceSubrange(..<32, with: GipCodec.scramble(plain, key: 0xFFFF))
        return bytes
    }

    static func run(_ files: URL, choices: Bool) async throws {
        let wuchang = try ReceiverImage.Bundled.wuchang.image(in: files), xbox = try ReceiverImage.Bundled.xbox360.image(in: files), sold = try ReceiverImage.Bundled.factory.image(in: files)
        let odd = unknown(wuchang.program), oddSold = unknown(sold.program)
        let manager = FileManager.default, root = manager.temporaryDirectory.appendingPathComponent("2bytes-any-\(getpid())")
        defer { try? manager.removeItem(at: root) }
        func running() -> [UInt8]? {
            let area: ReceiverFlash.Area = FakeReceiver.complete(device.flash, .first) ? .first : .second
            guard FakeReceiver.complete(device.flash, area) else { return nil }
            return [wuchang.program, xbox.program, sold.program, odd, oddSold].first { Array(device.flash[area.rawValue..<area.rawValue + $0.count]) == $0 }
        }
        /// What USB shows of the program that runs. `early`: before the Xbox 360 one changes its mode.
        func usb(early: Bool = false) -> USBDevice {
            let program = running(), id = plug
            if program == xbox.program { return USBDevice(id: id, product: early ? 0x10A8 : 0x10A9, revision: 0x0519) }
            return USBDevice(id: id, product: 0x1004, revision: program == wuchang.program ? 0x0519 : program == odd ? 0x0521 : program == sold.program ? 0x0152 : 0x0150)
        }
        func memory(_ program: [UInt8], _ area: ReceiverFlash.Area, junk: Bool) -> [UInt8] {
            var flash = SwitchTests.memory(sold, in: area)
            for index in area.rawValue..<area.rawValue + sold.program.count { flash[index] = 0xFF }
            flash.replaceSubrange(area.rawValue..<area.rawValue + program.count, with: program)
            if junk { // Left over from an earlier update, without a header.
                let other = area.other.rawValue
                flash.replaceSubrange(other + 32..<other + sold.program.count, with: sold.program[32...])
                for index in other..<other + 32 { flash[index] = 0 }
            }
            return flash
        }
        func window(_ folder: URL) -> ReceiverFlow {
            ReceiverFlow { stage, edition, report in
                stages.append(stage?.rawValue ?? "check")
                var job = ReceiverJob(copy: copy)
                job.folder = folder; job.pause = 1000; job.allowed = Set(ReceiverSwitch.Stage.allCases)
                job.scan = { [MainActor.assumeIsolated2 { usb(early: true) }] }
                job.firmwareImage = { $0 == .wuchang ? wuchang : $0 == .xbox360 ? xbox : sold }
                job.connect = { _, _, _ in device.relink(); return device }
                return try job.run(stage, edition: edition, report: report)
            }
        }
        /// One press of the button for `goal`, with every replug it asks for.
        func play(_ goal: Goal, _ folder: URL, _ name: String, fails: Bool = false) async throws -> ReceiverFlow {
            let home = Home(goals: [goal], devices: [], hasCopy: copy != nil, hasFirmware: true, hasRetail: true, hasWuchang: true, open: true), now = Date()
            home.soldAsWuchang = copy != nil
            _ = home.refresh(at: now, scan: { [usb()] }); _ = home.refresh(at: now + 11, scan: { [usb()] })
            let flow = window(folder); stages = []
            let ready = home.seriesReady || home.retail && home.runsRetail || goal == .xbox360 && home.converted
            if ready { check(works(goal), "\(name): ready"); return flow }
            check(home.obstacle == nil, "\(name): refused: \(home.obstacle ?? "")")
            flow.start(home.wish, home.firmware, on: (home.receiver ?? home.retailDongle)?.id, quick: home.quick, replacing: home.replacing)
            try await ReceiverFlowTests.settle(flow)
            for _ in 0..<6 where flow.phase == .unplug {
                let now = Date()
                flow.refreshed(receiver: nil, empty: true, at: now); flow.refreshed(receiver: nil, empty: true, at: now + 2)
                check(flow.phase == .plug, "\(name): asked to plug in")
                device.replug(); plug += 1
                let seen = usb(), mode = seen.product == WuchangMode.xbox360Product
                flow.refreshed(receiver: mode ? nil : seen.id, xbox360: mode, retail: seen.runsRetail, empty: false, at: now + 3)
                try await ReceiverFlowTests.settle(flow)
            }
            if !fails { guard case .done = flow.phase else { fatalError("FAIL: \(name): \(flow.phase) \(stages)") } }
            return flow
        }
        func works(_ goal: Goal) -> Bool {
            let program = running()
            switch goal { case .xbox360: return program == xbox.program; case .series: return program == wuchang.program || program == odd; default: return program == sold.program }
        }
        func same(_ before: [UInt8]) -> Bool { device.flash[..<0x2B00] == before[..<0x2B00] && device.flash[0x7D000...] == before[0x7D000...] }

        if choices {
        var number = 0
        for (label, program) in [("1.5.2", sold.program), ("5.1.9", wuchang.program), ("unknown 5.x", odd), ("unknown 1.x", oddSold)] {
            for area in [ReceiverFlash.Area.first, .second] {
                for goals in [[Goal.xbox360, .series, .factory], [.series, .xbox360, .factory, .xbox360], [.factory, .xbox360, .factory, .series]] {
                    number += 1
                    let folder = root.appendingPathComponent("\(number)"), before = memory(program, area, junk: number % 2 == 0)
                    device = FakeReceiver(before)
                    var path = "\(label) in \(area)"
                    for goal in goals {
                        path += " > \(goal)"
                        _ = try await play(goal, folder, path)
                        check(works(goal) && same(before), "\(path): \(stages)")
                    }
                }
            }
        }
        // The owner's copy lies on this Mac. Their dongle becomes as in it, another one gets the Wuchang firmware.
        let folder = root.appendingPathComponent("owner"), mine = memory(odd, .second, junk: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        copy = folder.appendingPathComponent("JS_3103_U_DG-test-\(Codec.sha256(mine).prefix(8)).bin"); try Data(mine).write(to: copy!)
        defer { copy = nil; UserDefaults.standard.removeObject(forKey: "soldAsWuchang") }
        device = FakeReceiver(mine)
        for goal in [Goal.xbox360, .factory] { _ = try await play(goal, folder, "own > \(goal)") }
        check(device.flash == mine, "the owner's dongle is as in the copy: \(stages)")
        for goal in [Goal.xbox360, .series] { _ = try await play(goal, folder, "own > \(goal)") }
        check(running() == odd, "Series gets the program from the copy: \(stages)")
        for area in [ReceiverFlash.Area.first, .second] {
            let other = memory(sold.program, area, junk: false); device = FakeReceiver(other)
            for goal in [Goal.xbox360, .factory] { _ = try await play(goal, folder, "another in \(area) > \(goal)") }
            check(running() == wuchang.program && same(other), "another dongle beside the owner's copy: \(stages)")
        }
        print("Dongle (any, \(number) dongles, every choice): \(passed) checks passed")
        return
        }

        // Interrupted at any moment, a dongle still has a complete program, and the same button finishes the work.
        let before = memory(sold.program, .first, junk: false), folder = root.appendingPathComponent("cuts")
        device = FakeReceiver(before); let whole = window(folder); stages = []
        whole.start(.new, .wuchang, on: plug, replacing: true); try await ReceiverFlowTests.settle(whole)
        check(whole.phase == .unplug && stages == ["check", "move"], "one firmware in the first area: \(stages)")
        let total = device.changes
        for cut in Set(Array(stride(from: 1, through: total, by: 211)) + Array(total - 3...total)).sorted() {
            for torn in 0..<3 {
                device = FakeReceiver(before); device.cutAt = cut; device.torn = torn
                let flow = window(folder); flow.start(.new, .wuchang, on: plug, replacing: true); try await ReceiverFlowTests.settle(flow)
                guard case .failed(_, let advice) = flow.phase else { fatalError("FAIL: cut \(cut) ignored: \(flow.phase)") }
                check(same(before) && running() != nil && !advice.isEmpty, "a complete program after \(cut)/\(torn)")
                device = FakeReceiver(device.flash); plug += 1
                _ = try await play(.series, folder, "after \(cut)/\(torn)"); check(works(.series) && same(before), "finished after \(cut)/\(torn)")
            }
        }
        // One wrong bit: the running program stays the one that starts.
        for fault in [total - 900, total - 400, total - 1] {
            device = FakeReceiver(before); device.faultAt = fault
            let flow = window(folder); flow.start(.new, .wuchang, on: plug, replacing: true); try await ReceiverFlowTests.settle(flow)
            guard case .failed = flow.phase else { fatalError("FAIL: fault \(fault) ignored") }
            check(running() == sold.program && same(before), "fault \(fault)")
        }
        // A chip that erases more than asked is found out in the middle of the free area.
        for size in [0x200, 0x1000, 0x10000] {
            let from = memory(sold.program, .first, junk: true); device = FakeReceiver(from); device.eraseSize = size
            let wide = window(folder); wide.start(.new, .wuchang, on: plug, replacing: true); try await ReceiverFlowTests.settle(wide)
            guard case .failed(_, let stop) = wide.phase else { fatalError("FAIL: wide erase ignored") }
            check(stop.contains("Прежняя прошивка цела") && same(from) && device.flash[..<0x40500] == from[..<0x40500] && running() == sold.program, "wide erase \(size): \(stop)")
        }
        // Another complete program in the second area, which does not run.
        do {
            var both = memory(sold.program, .first, junk: false); both.replaceSubrange(0x40500..<0x40500 + odd.count, with: odd); device = FakeReceiver(both)
            _ = try await play(.series, root.appendingPathComponent("two"), "two programs"); check(works(.series) && same(both), "two programs: \(stages)")
        }
        // The Xbox 360 firmware alone, on a connection that lasts.
        do {
            device = FakeReceiver(memory(xbox.program, .first, junk: false))
            do { try ReceiverMove(program: wuchang, refused: xbox, session: SwitchTests.session(device), permit: .secondArea(device), header: .firstArea(device, headerOnly: true)).run(); fatalError("FAIL: 6.19 moved") }
            catch { check(error as? ReceiverSwitch.Failure == .single && device.changes == 0, "6.19 alone is refused by the move itself: \(error)") }
        }

        // The Xbox 360 firmware alone in a dongle: nothing safe can be done, so nothing is.
        for area in [ReceiverFlash.Area.first, .second] {
            device = FakeReceiver(memory(xbox.program, area, junk: false))
            for goal in [Goal.series, .factory] {
                let flow = try await play(goal, folder, "only 6.19", fails: true)
                guard case .failed(_, let advice) = flow.phase else { fatalError("FAIL: only 6.19: \(flow.phase)") }
                check(device.changes == 0 && advice.contains("Ничего не записано"), "only 6.19 in \(area): \(advice)")
                device.relink()
            }
        }
        // Another loader, and a damaged fingerprint.
        var strange = before; strange[0x1800] ^= 1; device = FakeReceiver(strange); device.mode = 1
        let refused = window(folder); refused.start(.new, .xbox360, on: plug); try await ReceiverFlowTests.settle(refused)
        guard case .failed = refused.phase else { fatalError("FAIL: unknown loader accepted") }
        check(device.changes == 0, "unknown loader refused")
        let odds = root.appendingPathComponent("odd"); device = FakeReceiver(memory(odd, .second, junk: false))
        _ = try await play(.xbox360, odds, "fingerprint")
        let saved = ReceiverBase.saved(in: odds); check(saved.count == 1, "one fingerprint is kept")
        for file in try manager.contentsOfDirectory(at: odds, includingPropertiesForKeys: nil) where file.pathExtension == "json" { try Data("{}".utf8).write(to: file) }
        let lost = device.flash, blind = try await play(.series, odds, "lost fingerprint", fails: true)
        guard case .failed = blind.phase else { fatalError("FAIL: cleared without a way back: \(blind.phase)") }
        check(device.flash == lost, "without a proven way back nothing is cleared")
        // Nothing outside the second area, and nothing but the old header.
        let link = FakeReceiver(before), session = try SwitchTests.session(link)
        for command in [GipRequest.erase(address: 0x40400, unit: .page), .erase(address: 0x7D000, unit: .page), .program(address: 0x7CFFF, bytes: [0, 0]), .erase(address: 0x70000, unit: .block), .reset] {
            do { try session.change(command, permit: .secondArea(link)); fatalError("FAIL: \(command) allowed") } catch { check(error as? GipSession.Failure == .writeNotPermitted, "outside the second area") }
        }
        print("Dongle (any, interrupted): \(passed) checks passed")
    }
}

extension MainActor {
    /// The job runs beside the main thread, which only waits meanwhile.
    nonisolated static func assumeIsolated2<T>(_ body: @MainActor () -> T) -> T { withoutActuallyEscaping(body) { unsafeBitCast($0, to: (() -> T).self)() } }
}
