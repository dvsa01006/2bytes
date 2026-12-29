import Foundation

/// Every change of the dongle, with interruptions, on a simulated receiver.
struct SwitchTests {
    nonisolated(unsafe) static var passed = 0
    static func check(_ ok: Bool, _ name: String) { guard ok else { fatalError("FAIL: \(name)") }; passed += 1 }

    static func session(_ device: FakeReceiver) throws -> GipSession {
        let session = GipSession(link: device, timing: .init(acknowledgement: 5, reply: 5, frameAttempts: 1, requestAttempts: 1))
        try session.open()
        return session
    }

    static func switcher(_ device: FakeReceiver, _ copy: [UInt8], _ new: ReceiverImage, _ stage: ReceiverSwitch.Stage? = nil) throws -> ReceiverSwitch {
        try ReceiverSwitch(copy: copy, new: new, session: session(device), permit: .firstArea(device, headerOnly: stage == .undo))
    }

    /// `add`, start, `undo`, start, `restore`: the memory must be the original again, also when
    /// any of the stages is interrupted. The old program is complete at every moment.
    static func switchThereAndBack(_ original: [UInt8], to new: ReceiverImage) throws {
        func stage(_ stage: ReceiverSwitch.Stage, _ device: FakeReceiver) throws { try switcher(device, original, new, stage).run(stage) }
        func safe(_ flash: [UInt8]) -> Bool {
            flash[..<0x2B00] == original[..<0x2B00] && flash[0x40500...] == original[0x40500...] && FakeReceiver.complete(flash, .second)
        }
        func finish(_ flash: [UInt8]) throws -> Bool { // What `check` would lead to after an interruption.
            let first = FakeReceiver(flash)
            let running = try switcher(first, original, new).state().running
            first.replug()
            if running == .first { try stage(.undo, first); first.replug() }
            try stage(.restore, first)
            return first.flash == original
        }
        var before = original
        for name in [ReceiverSwitch.Stage.add, .undo, .restore] {
            let whole = FakeReceiver(before); try stage(name, whole)
            check(safe(whole.flash), "\(name) keeps the old program, the loader and the settings")
            check(FakeReceiver.complete(whole.flash, .first) == (name == .add), "\(name): new program")
            let total = whole.changes
            for cut in Set(Array(stride(from: 1, through: total, by: 97)) + Array(max(1, total - 3)...total)).sorted() {
                for torn in 0..<3 {
                    let device = FakeReceiver(before); device.cutAt = cut; device.torn = torn
                    do { try stage(name, device); fatalError("FAIL: \(name) cut \(cut) ignored") } catch is FakeReceiver.Unplugged {}
                    catch { check(name == .add && error as? ReceiverSwitch.Failure == .unsure && cut == total, "unsure only at the header page: \(error)") }
                    guard safe(device.flash), try finish(device.flash) else { fatalError("FAIL: \(name) cut \(cut)/\(torn)") }
                    passed += 1
                }
            }
            before = whole.flash
            print("  \(name): \(total) changes")
        }
        check(before == original, "the original memory again")
    }

    static func memory(_ image: ReceiverImage, in area: ReceiverFlash.Area) -> [UInt8] {
        var flash = [UInt8](repeating: 0xFF, count: 0x80000)
        flash.replaceSubrange(0..<0x2B00, with: image.mainLoader)
        flash.replaceSubrange(area.rawValue..<area.rawValue + image.program.count, with: image.program)
        if area == .second { for index in 0x2B00..<0x2B20 { flash[index] = 0 } }
        for index in 0x7DF00..<0x7E400 { flash[index] = UInt8(truncatingIfNeeded: index) }
        return flash
    }

    static func run(_ folder: URL, _ part: String) throws {
        let wuchang = try ReceiverImage.Bundled.wuchang.image(in: folder), stock = try ReceiverImage.Bundled.factory.image(in: folder)
        if part == "beside" {
            do { // Another program beside the running one, and back.
                var flash = memory(stock, in: .second)
                flash.replaceSubrange(0x2B20..<0x2B00 + wuchang.program.count, with: wuchang.program[32...])
                flash.replaceSubrange(0x10000..<0x11B00, with: stock.spareLoader)
                try switchThereAndBack(flash, to: wuchang)
                let copy = flash
                func work(_ device: FakeReceiver) throws -> ReceiverSwitch { try switcher(device, copy, wuchang) }

                // The permits that a physical receiver gets.
                let device = FakeReceiver(flash), link = try session(device)
                let area = WritePermit.firstArea(device, headerOnly: false), header = WritePermit.firstArea(device, headerOnly: true)
                func refused(_ command: GipRequest, _ permits: [WritePermit]) {
                    for permit in permits {
                        do { try link.change(command, permit: permit); fatalError("FAIL: \(command) allowed") } catch { check(error as? GipSession.Failure == .writeNotPermitted, "outside the first area") }
                    }
                }
                for command in [GipRequest.erase(address: 0x2A00, unit: .page), .erase(address: 0x40500, unit: .page), .erase(address: 0x2000, unit: .sector),
                                .erase(address: 0x40000, unit: .sector), .erase(address: 0, unit: .block), .erase(address: 0x40000, unit: .block),
                                .program(address: 0x2AFF, bytes: [0, 0]), .program(address: 0x404FF, bytes: [0, 0]), .program(address: 0x40500, bytes: [0]),
                                .reset, .allowRange(start: 0, end: 0), .allowRange(start: 0x2B00, end: 0x3000)] { refused(command, [area, header]) }
                for command in [GipRequest.erase(address: 0x2B00, unit: .page), .program(address: 0x2B20, bytes: [0]), .program(address: 0x2B00, bytes: Array(repeating: 0, count: 33))] { refused(command, [header]) }
                check(device.ops.isEmpty && device.changes == 0, "nothing sent outside the first area")

                for address in [0, 0x1100, 0x2AFF, 0x40600, 0x7CFFF] { // Another receiver, or damaged memory.
                    for stage in [ReceiverSwitch.Stage.add, .undo, .restore] where stage != .undo || address != 0x7CFFF { // `undo` ignores the gap.
                        let device = FakeReceiver(flash); device.flash[address] ^= 1; device.mode = 2
                        do { try work(device).run(stage); fatalError("FAIL: other memory accepted") } catch {}
                        check(device.changes == 0, "\(stage) refuses other memory")
                    }
                }
                check((try? switcher(FakeReceiver(flash), memory(stock, in: .first), wuchang)) == nil, "copy of the first area refused")

                let both = FakeReceiver(flash)
                try work(both).run(.add)
                for fault in [both.changes - 900, both.changes - 300, both.changes - 1] { // One wrong bit in a page of the program.
                    let device = FakeReceiver(flash); device.faultAt = fault
                    do { try work(device).run(.add); fatalError("FAIL: fault ignored") } catch is GipSession.Failure {} catch is ReceiverSwitch.Failure {}
                    check(!FakeReceiver.complete(device.flash, .first) && FakeReceiver.complete(device.flash, .second), "damaged program gets no header")
                }
                both.replug()
                check(try work(both).state() == .init(running: .first, added: true, original: false), "new program runs")
                for stage in [ReceiverSwitch.Stage.add, .restore] {
                    let again = FakeReceiver(both.flash)
                    do { try work(again).run(stage); fatalError("FAIL: running program overwritten") } catch { check(error as? ReceiverSwitch.Failure == .running && again.changes == 0, "\(stage) refuses while the new program runs") }
                }
                // The way back works although the new program, its area or an unused gap is damaged.
                for address in [0x2B40, 0x20000, 0x40000, 0x7CFFF] {
                    let device = FakeReceiver(both.flash); device.flash[address] ^= 1; device.mode = 1
                    try switcher(device, copy, wuchang, .undo).run(.undo)
                    check(device.changes == 1 && !FakeReceiver.complete(device.flash, .first), "undo with damage at \(address)")
                }
                for address in [0x1100, 0x50000] { // But not without a complete program to return to.
                    let device = FakeReceiver(both.flash); device.flash[address] ^= 1; device.mode = 1
                    do { try switcher(device, copy, wuchang, .undo).run(.undo); fatalError("FAIL: undo without a way back") } catch {}
                    check(device.changes == 0, "undo needs its way back")
                }
                // Cleared, but not replugged: the new program still runs.
                let waiting = FakeReceiver(both.flash); waiting.mode = 1
                try switcher(waiting, copy, wuchang, .undo).run(.undo)
                for stage in [ReceiverSwitch.Stage.add, .undo, .restore] {
                    waiting.relink()
                    do { try switcher(waiting, copy, wuchang, stage).run(stage); fatalError("FAIL: \(stage) before a replug") }
                    catch { check(error as? ReceiverSwitch.Failure == .stopped && waiting.changes == 1, "\(stage) asks for a replug: \(error)") }
                }
                // One wrong bit in the last page: the header is cleared again at once.
                let wrong = FakeReceiver(flash); wrong.faultAt = 1938
                do { try work(wrong).run(.add); fatalError("FAIL: wrong last page ignored") }
                catch { check(error as? ReceiverSwitch.Failure == .cleared && wrong.changes == 1939 && wrong.flash[0x2B00..<0x2B20].allSatisfy { $0 == 0 }, "last page: \(error)") }
                // A chip that erases more per request is found out far from the loader and the running program.
                for size in [0x200, 0x1000, 0x8000, 0x10000] {
                    for stage in [ReceiverSwitch.Stage.add, .restore] {
                        let from = stage == .add ? flash : both.flash, wide = FakeReceiver(from); wide.eraseSize = size; wide.mode = 2
                        do { try work(wide).run(stage); fatalError("FAIL: wide erase ignored") } catch { check(error as? ReceiverSwitch.Failure == .wide, "wide erase \(size): \(error)") }
                        check(wide.flash[..<0x2B00] == flash[..<0x2B00] && wide.flash[0x40500...] == flash[0x40500...] && !FakeReceiver.complete(wide.flash, .first), "\(stage), erase \(size): loader, running program and settings stay")
                    }
                }
                do { // The process slept past every deadline, but each answer was already there.
                    let slow = FakeReceiver(flash); slow.stall = 2_000
                    let session = GipSession(link: slow, timing: .init(acknowledgement: 0.001, reply: 0.001, frameAttempts: 1, requestAttempts: 1))
                    try session.open()
                    check(try ReceiverUpdate(image: wuchang, session: session).inspect() == .second, "late answers are read")
                }
                // A receiver that prefers its old program although both are complete.
                let old = FakeReceiver(both.flash); old.mode = 2
                check(try work(old).state() == .init(running: .second, added: true, original: false), "old program runs beside the new one")
                let direct = FakeReceiver(both.flash); direct.mode = 2
                try work(direct).run(.restore)
                check(direct.flash == flash, "restored without undo")
            }
        } else {
            do { // The Xbox 360 variant: it leaves this USB mode after a few requests.
                let xbox = try ReceiverImage.Bundled.xbox360.image(in: folder)
                var flash = memory(stock, in: .second)
                flash.replaceSubrange(0x2B20..<0x2B00 + wuchang.program.count, with: wuchang.program[32...])
                try switchThereAndBack(flash, to: xbox)
                let added = FakeReceiver(flash)
                try switcher(added, flash, xbox).run(.add)
                let timing = GipSession.Timing(acknowledgement: 5, reply: 5, frameAttempts: 1, requestAttempts: 1)
                func quick(_ devices: [FakeReceiver]) throws -> [ReceiverSwitch.Event] {
                    var left = devices, events: [ReceiverSwitch.Event] = []
                    try ReceiverSwitch.quickUndo(bases: [ReceiverBase(copy: flash, program: ReceiverImage(copy: flash))], new: xbox, timing: timing, next: { left.isEmpty ? nil : left.removeFirst() }) { events.append($0) }
                    check(left.isEmpty, "every connection used")
                    return events
                }
                func start(_ memory: [UInt8], requests: Int = .max) -> FakeReceiver { let device = FakeReceiver(memory); device.requestLimit = requests; return device }
                // C0, the version, three checksums, the write, and a checksum to confirm it.
                let whole = start(added.flash, requests: 7)
                check(try quick([whole]).last == .willWrite && whole.changes == 1, "seven requests are enough")
                check(!FakeReceiver.complete(whole.flash, .first) && whole.flash[0x2B20...] == added.flash[0x2B20...] && whole.flash[..<0x2B00] == flash[..<0x2B00], "only the header is cleared")
                whole.requestLimit = .max; whole.replug()
                try switcher(whole, flash, xbox).run(.restore)
                check(whole.flash == flash, "the original memory again")
                for requests in 0..<6 { // Too late three times, then in time.
                    let late = (0..<3).map { _ in start(added.flash, requests: requests) }, device = start(added.flash)
                    let events = try quick(late + [device])
                    check(events.count == (requests < 5 ? 5 : 8) && late.allSatisfy { $0.changes == 0 && $0.flash == added.flash } && device.changes == 1, "late after \(requests) requests: \(events)")
                }
                // The write arrived, the answer did not: the next connection finds the header cleared.
                let silent = start(added.flash, requests: 6), next = start(whole.flash)
                next.flash.replaceSubrange(0x2B00..<0x2B20, with: [UInt8](repeating: 0, count: 32))
                do { _ = try quick([silent, next]); fatalError("FAIL: cleared twice") } catch { check(error as? ReceiverSwitch.Failure == .stopped && silent.changes == 1 && next.changes == 0, "cleared before: \(error)") }
                for torn in 0..<3 { // Unplugged during the write itself.
                    let device = start(added.flash); device.cutAt = 1; device.torn = torn
                    do { _ = try quick([device]); fatalError("FAIL: cut ignored") } catch { check(error as? ReceiverSwitch.Failure == .missed, "cut: \(error)") }
                    check(FakeReceiver.complete(device.flash, .second) && FakeReceiver.complete(device.flash, .first) == (torn == 0), "a complete program after a cut")
                }
                func refused(_ name: String, _ failure: ReceiverSwitch.Failure, _ memory: [UInt8]) {
                    let device = start(memory)
                    do { _ = try quick([device]); fatalError("FAIL: \(name) accepted") } catch { check(error as? ReceiverSwitch.Failure == failure && device.changes == 0, "\(name): \(error)") }
                }
                for (name, address, failure) in [("loader", 0x1800, ReceiverUpdate.Failure.loader), ("model", 0x1010, .product)] { // Refused as in every other stage.
                    var other = added.flash
                    if name == "model" {
                        var head = Array(other[0x1000..<0x1020]); head.replaceSubrange(16..<32, with: Array("JS_3103_X_DG".utf8) + [0, 0xFF, 0xFF, 0xFF])
                        let plain = GipCodec.scramble(head, key: 0xFFFF); head.replaceSubrange(0..<2, with: GipCodec.scramble(GipCodec.le(GipCodec.crc16(plain[2...])), key: 0xFFFF))
                        other.replaceSubrange(0x1000..<0x1020, with: head)
                    } else { other[address] ^= 1 }
                    let device = start(other)
                    do { _ = try quick([device]); fatalError("FAIL: another \(name) accepted") } catch { check(error as? ReceiverUpdate.Failure == failure && device.changes == 0, "quick undo, another \(name): \(error)") }
                }
                for address in [0x40500, 0x40520, 0x60000] { var other = added.flash; other[address] ^= 1; refused("damaged way back", .otherDevice(0x40500), other) }
                var other = added.flash; other.replaceSubrange(0x2B00..<0x2B00 + wuchang.program.count, with: wuchang.program)
                let any = start(other) // 5.1.9, or a header torn by an earlier write.
                _ = try quick([any])
                check(any.changes == 1 && !FakeReceiver.complete(any.flash, .first), "5.1.9 beside it is undone as well")
                other.replaceSubrange(0x2B00..<0x2B10, with: [UInt8](repeating: 0, count: 16))
                let torn = start(other)
                _ = try quick([torn])
                check(torn.changes == 1 && torn.flash[0x2B00..<0x2B20].allSatisfy { $0 == 0 }, "torn header cleared")
                var erased = flash; erased.replaceSubrange(0x2B00..<0x2B20, with: [UInt8](repeating: 0xFF, count: 32))
                refused("erased header", .stopped, erased)
                refused("nothing beside it", .stopped, flash)
                do { _ = try quick([]); fatalError("FAIL: nothing plugged in") } catch { check(error as? ReceiverSwitch.Failure == .missed, "time is up") }
                check(xbox.program.count == wuchang.program.count && xbox.program[..<32] != wuchang.program[..<32] && xbox.mainLoader == wuchang.mainLoader, "told apart by the header")
            }
        }
        print("Dongle (\(part)): \(passed) checks passed")
    }
}
