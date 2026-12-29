import Foundation

/// NOR flash behind the boot-mode reader. Interrupted operations leave damaged data.
final class FakeController: BootLink {
    struct Unplugged: Error {}
    struct Lost: Error {}
    var flash: [UInt8]
    var changes = 0, reads = 0
    /// Every change: "E" erases a sector, "P" programs a page.
    var ops: [(kind: String, address: Int)] = []
    /// This read returns one wrong bit.
    var badRead: Int?
    /// During this change a byte of the settings changes too.
    var strayAt: Int?
    /// The cable is pulled during this change; `torn` picks how much of it happened.
    var cutAt: Int?, torn = 0
    /// This change stores one wrong bit.
    var faultAt: Int?
    /// The answer to this change is lost; `all` also loses the change.
    var lostAt: (change: Int, all: Bool)?
    /// Erases this much around the requested address.
    var eraseSize = Flash.sector
    var name = "BR23", flashID: UInt8 = 0x14
    private var dead = false, stalled = false
    init(_ flash: [UInt8]) { self.flash = flash }

    func recover() throws { if dead { throw Unplugged() }; stalled = false }
    func transfer(_ c: [UInt8], output: [UInt8], input: Int) throws -> [UInt8] {
        if dead { throw Unplugged() }
        if stalled { throw Lost() }
        func pad(_ s: String, _ n: Int) -> [UInt8] { Array(s.utf8) + Array(repeating: 0x20, count: n - s.utf8.count) }
        if c.count == 6 { return Array(repeating: 0, count: 8) + pad(name, 8) + pad("UBOOT1.00", 16) + pad("1.00", 4) }
        let address = Int(c[2]) << 24 | Int(c[3]) << 16 | Int(c[4]) << 8 | Int(c[5]), length = Int(c[6]) << 8 | Int(c[7])
        func echo(_ data: [UInt8] = []) -> [UInt8] { [c[0], c[1]] + data + Array(repeating: 0, count: 14 - data.count) }
        switch (c[0], c[1]) {
        case (0xFB, 0x06): return []
        case (0xFB, 0x08): return echo()
        case (0xFC, 0x0A): return echo([3, 0xC9, flashID, 0x60, 0xEB, 0])
        case (0xFD, 0x05): reads += 1
            var bytes = Array(flash[address..<address + length])
            if reads == badRead { bytes[0] ^= 1 }
            return bytes
        case (0xFB, 0x01):
            precondition(address % Flash.sector == 0 && (0x11000..<0xFC000).contains(address), "erase \(address)")
            ops.append(("E", address))
            let base = address / eraseSize * eraseSize
            change(eraseSize, [0, 0x5C3, 0x1000]) { flash[base + $0] = 0xFF }
            if dead { throw Unplugged() }
            return echo()
        case (0xFB, 0x04):
            precondition(length == 256 && output.count == 256 && address % 256 == 0 && (0x11000..<0xFC000).contains(address), "write \(address)")
            precondition(Codec.u16(c, 9) == Codec.crc16(output))
            ops.append(("P", address))
            change(256, [0, 37, 256]) { flash[address + $0] &= output[$0] }
            if changes == faultAt { flash[address] ^= 1 }
            if dead { throw Unplugged() }
            if stalled { throw Lost() }
            return []
        default: fatalError("command \(c)")
        }
    }
    private func change(_ full: Int, _ parts: [Int], _ apply: (Int) -> Void) {
        changes += 1
        dead = changes == cutAt
        stalled = changes == lostAt?.change
        if changes == strayAt { flash[0xFC010] ^= 1 }
        for index in 0..<(dead ? parts[torn] : stalled && lostAt!.all ? 0 : full) { apply(index) }
    }
}

/// `Tests [N OF] [BACKUP]`: N of OF takes a part of the interruptions. BACKUP is a private memory copy
/// of a real controller; without it a synthetic one is used. Never opens a USB device.
@main
enum Tests {
    nonisolated(unsafe) static var passed = 0
    static func check(_ ok: Bool, _ name: String) { guard ok else { fatalError("FAIL: \(name)") }; passed += 1 }
    static func fails<E: Error & Equatable>(_ name: String, _ expected: E, _ body: () throws -> Void) {
        do { try body() } catch { return check(error as? E == expected, "\(name): \(error)") }
        fatalError("FAIL: \(name) did not throw")
    }

    static let reader = [UInt8](repeating: 0x42, count: BootSession.readerSize)
    static func open(_ device: FakeController) throws -> BootSession {
        let session = BootSession(link: device, readerHash: Codec.sha256(reader))
        try session.identify(); try session.start(reader: reader)
        return session
    }
    static func use(_ device: FakeController, _ firmware: Firmware, xbox: Bool, retail: [UInt8]? = nil, log: (String) -> Void = { _ in }) throws {
        try Helper.perform(target(xbox, retail), session: open(device), switcher: Switch(firmware: firmware, files: retail.map { [$0] } ?? []), save: { check($0 == device.flash, "the copy holds the memory") }, willWrite: {}, log: log)
    }

    static func target(_ xbox: Bool, _ retail: [UInt8]? = nil) -> Helper.Target { retail != nil ? .retail : xbox ? .both : .stock }

    /// A made-up controller: no vendor code, only the same layout.
    static func synthetic() -> ([UInt8], Firmware) {
        var random = SystemRandomNumberGenerator()
        func header(_ bytes: [UInt8]) -> [UInt8] {
            Codec.scramble(Codec.le(Codec.crc16(Array(bytes[2...]))) + bytes[2...], key: 0xFFFF)
        }
        var loader = (0..<Flash.sector).map { _ in UInt8.random(in: 0...255, using: &random) }
        // Version and name are stored in the clear, so the checksum is made over their scrambled form.
        var clear = [UInt8](repeating: 0, count: 32)
        clear.replaceSubrange(4..<8, with: Array("9.99".utf8)); clear.replaceSubrange(16..<32, with: Array("TEST_PAD".utf8) + [UInt8](repeating: 0xFF, count: 8))
        let plain = Codec.scramble(clear, key: 0xFFFF)
        clear.replaceSubrange(0..<2, with: Codec.scramble(Codec.le(Codec.crc16(Array(plain[2...]))), key: 0xFFFF))
        loader.replaceSubrange(0..<32, with: clear)

        let length = 0x68887
        var body = (0..<length).map { UInt8(truncatingIfNeeded: $0 &* 31 ^ $0 >> 7) }
        let edits = [Firmware.Edit(offset: 0xD42B, old: 0x06, new: 0x0A), Firmware.Edit(offset: 0xD441, old: 0x23, new: 0x25)]
        for edit in edits { body[edit.offset - 32] = edit.old }
        let stored = Array(Firmware.decoded([UInt8](repeating: 0, count: 32) + body)[32...])
        var head = [UInt8](repeating: 0, count: 32)
        head.replaceSubrange(2..<4, with: Codec.le(Codec.crc16(body))); head.replaceSubrange(4..<8, with: Codec.le(UInt32(Codec.crc16(stored))))
        head.replaceSubrange(8..<12, with: Codec.le(UInt32(length)))
        let program = header(head) + stored

        var flash = [UInt8](repeating: 0xFF, count: Flash.size)
        for base in Flash.loaders { flash.replaceSubrange(base..<base + Flash.sector, with: loader) }
        flash.replaceSubrange(0x86F00..<0x86F00 + program.count, with: program)
        for index in 0x11000..<0x20000 { flash[index] = UInt8(truncatingIfNeeded: index &* 13) } // Remains of an older firmware.
        for index in 0xFC000..<0xFC800 { flash[index] = UInt8(truncatingIfNeeded: index &* 7) }
        return (flash, Firmware(name: "test", version: "9.99", product: "TEST_PAD", loader: Firmware.maskedLoader(flash, at: 0), program: Codec.sha256(program), edits: edits))
    }

    static func main() async throws {
        var arguments = Array(CommandLine.arguments.dropFirst()), part = 0, of = 1
        if arguments.count >= 2, let first = Int(arguments[0]), let second = Int(arguments[1]) { part = first; of = second; arguments.removeFirst(2) }
        let (flash, firmware) = try arguments.first.map { (Array(try Data(contentsOf: URL(fileURLWithPath: $0))), Firmware.wuchang544) } ?? synthetic()
        try interruptions(flash, firmware, part, of)
        try retail(flash, firmware, part, of)
        try strangers(flash, part, of)
        if part == 0 { try refusals(flash, firmware); try files(); try await window(); try await colour() }
        print("Part \(part + 1) of \(of): \(passed) checks passed")
    }

    final class FakeRecord: ColourLink {
        var record: [UInt8], writes = 0, mute = false, deaf = false, spoils = false, dies = false
        init(_ record: [UInt8]) { self.record = record }
        func ask(_ packet: [UInt8]) throws -> [UInt8]? {
            check(packet.count == 64 && Array(packet[..<3]) == [0x0F, 0x42, 0x54] && (packet[3] == 6 || packet[3] == 7), "only the two known commands")
            if mute || dies && writes > 0 { return nil }
            if packet[3] == 7 { writes += 1; if !deaf { record = Array(packet[4...]) }; if spoils { record[40] ^= 1 }; return nil }
            return [0x10, 0x42, 0x54, 6] + record
        }
    }

    @MainActor static func colour() async throws {
        // As read from a real controller with 5.4.4.
        let real: [UInt8] = [0xA7, 0x10, 0xA8, 0x10] + Array("GameSir-G7 Pro".utf8) + [UInt8](repeating: 0, count: 42)
        func change(_ pad: FakeRecord, _ look: String, _ notes: (String) throws -> Void = { _ in }) throws -> Bool {
            try Colour.change(to: Numbers.known[look]!, pad, note: notes, willWrite: {}, pause: {})
        }
        check(Numbers.known["Purple"] == Numbers(controller: 0x10BF, dongle: 0x10C1) && Numbers.known["Orange"] == Numbers(controller: 0x10C2, dongle: 0x10C0) && Numbers.known["ZZZ"] == nil, "pairs from Nexus")
        check(Set(Numbers.known.keys).isSubset(of: Look.all.map(\.id)), "every number has a picture")
        for (look, numbers) in Numbers.known {
            check(Edition.colour([USBDevice(id: 1, product: numbers.controller, revision: 0x0544)]) == look, "\(look) is recognised")
            let pad = FakeRecord(real), changes = look != "WuchangFallenFeathers"
            let first = try change(pad, look), again = try change(pad, look)
            check(first == changes && !again && pad.writes == (changes ? 1 : 0) && pad.record == numbers.bytes + real[4...], "\(look) is written once")
            _ = try change(pad, "WuchangFallenFeathers"); check(pad.record == real, "and back from \(look)")
        }
        let half = FakeRecord([0x03, 0x10] + real[2...]) // Only the first number was changed before.
        check(try change(half, "White") && half.record[..<4] == [0x03, 0x10, 0x04, 0x10], "the second number is added")
        var tail = real; tail[50] = 9; let kept = FakeRecord(tail); _ = try change(kept, "Black"); check(kept.record[50] == 9, "the rest is kept")
        var zenless = real; zenless[0] = 0x5D; var named = real; named[6] = 0x20
        for strange in [zenless, named, [UInt8](repeating: 0xFF, count: 60), [UInt8](repeating: 0, count: 60)] {
            let pad = FakeRecord(strange); fails("a strange record", Colour.Failure.unknown) { _ = try change(pad, "White") }; check(pad.writes == 0, "nothing written")
        }
        let mute = FakeRecord(real); mute.mute = true; fails("no answer", Colour.Failure.silent) { _ = try change(mute, "White") }
        for spoil in [\FakeRecord.deaf, \.spoils, \.dies] {
            let pad = FakeRecord(real); pad[keyPath: spoil] = true
            fails("the record is wrong", Colour.Failure.unsure) { _ = try change(pad, "White") }; check(pad.writes == 1, "never written twice")
        }
        let unsaved = FakeRecord(real)
        fails("no journal", CocoaErrorStub.full) { _ = try change(unsaved, "White") { _ in throw CocoaErrorStub.full } }; check(unsaved.writes == 0, "nothing without a journal")

        // The window.
        var painted = 0
        func run(_ work: @escaping Painter.Work) async throws -> Painter {
            let painter = Painter(work: work); painter.start("White") { painted += 1 }; check(painter.phase == .connect, "asks to connect")
            painter.finish(); painter.start("Black") {}; check(painter.phase == .connect, "one at a time")
            for _ in 0..<3000 where painter.busy { try await Task.sleep(for: .milliseconds(1)) }
            return painter
        }
        check(try await run { numbers, report in guard numbers == Numbers.known["White"] else { return false }; report(.found); return true }.phase == .done && painted == 1, "painted")
        check(try await run { _, _ in false }.phase == .ready && painted == 1, "stopped")
        check(try await run { _, _ in throw Colour.Failure.unsure }.phase == .failed(Colour.Failure.unsure.localizedDescription, Colour.Failure.unsure.advice), "failed")
        let none = Painter { _, _ in fatalError() }; none.start("Blue") {}; check(none.phase == .ready, "a colour without a number")
        let waiting = Painter { _, _ in while !Task.isCancelled { usleep(1000) }; return false }
        waiting.start("White") {}; waiting.stop(); for _ in 0..<3000 where waiting.busy { try await Task.sleep(for: .milliseconds(1)) }
        check(waiting.phase == .ready, "the wait can be stopped")

        for key in ["look", "painted", "colour", "macMode", "retailPad", "padLine", "padVersion"] { UserDefaults.standard.removeObject(forKey: key) }
        let home = Home(); check(home.toPaint == nil, "no colour chosen")
        home.look = "Blue"; check(home.toPaint == nil, "no number for it"); home.look = "White"; check(home.toPaint == "White", "to be written")
        home.didPaint("White"); check(home.toPaint == nil && Home().toPaint == nil && home.colour == "White", "written and remembered")
        home.glance { [USBDevice(id: 1, product: 0x1003, revision: 0x0544)] }; check(home.toPaint == nil, "still white")
        home.glance { [USBDevice(id: 1, product: 0x10A7, revision: 0x0544)] }; check(home.toPaint == "White", "another firmware took it away")
        home.didPaint("White"); home.didWrite(.stock, changed: true); check(home.toPaint == nil && home.macMode == .off && Home().macMode == .off, "off, the colour stays")
        home.didWrite(.xbox, changed: true); check(home.toPaint == nil && home.macMode == .on && Home().macMode == .on, "on, the colour stays")
        home.didWrite(.retail, changed: true); check(home.toPaint == "White" && home.macMode == nil, "retail firmware")
        home.didPaint("White"); home.didWrite(.xbox, changed: true); check(home.toPaint == "White" && home.macMode == .on, "back from retail")
        // The second step only says whether the controller is ready.
        func ready(_ goal: Goal, wuchang: Bool = false) -> Bool? { let choice = Home(goals: [goal]); choice.soldAsWuchang = wuchang
            check(choice.padReady == nil && choice.shownMode == nil, "no status without the controller"); 
            _ = choice.refresh(scan: { [USBDevice(id: 9, product: 0x1022, revision: 0x0521)] }) // Through the dongle, which tells nothing about its firmware.
            return choice.padReady }
        func plug(_ revision: UInt16, product: UInt16 = 0x1022) { home.glance { [USBDevice(id: 1, product: product, revision: revision)] } }
        check(ready(.series) == true && ready(.xbox360) == true && ready(.ios) == true && ready(.factory) == false && ready(.factory, wuchang: true) == false, "5.4.4 with the mode on")
        home.didWrite(.stock, changed: true)
        check(ready(.series) == true && ready(.ios) == false && ready(.factory) == false && ready(.factory, wuchang: true) == true, "the stock 5.4.4")
        plug(0x0521); check(home.padLine == 5 && ready(.series) == true, "the version of the dongle is not the controller's")
        plug(0x0152); check(home.padLine == 5, "nor that of a retail dongle")
        plug(0x0244); check(home.padLine == 2 && home.macMode == nil && ready(.series) == false && ready(.xbox360) == false && ready(.factory) == true && ready(.ios) == nil, "the retail one on the cable")
        plug(0x0544, product: 0x1003); check(home.padLine == 5 && ready(.series) == true && ready(.factory) == false && ready(.factory, wuchang: true) == nil, "5.4.4 on the cable, the mode is unknown")
        UserDefaults.standard.removeObject(forKey: "padVersion"); check(ready(.series) == nil && ready(.factory) == nil, "never seen")
        UserDefaults.standard.removeObject(forKey: "soldAsWuchang")
        home.didWrite(.xbox, changed: true)
        home.look { .off }; check(home.macMode == .off, "seen over Bluetooth"); check(home.shownMode == .off && home.padHere, "shown while it is connected"); home.look { nil }; check(home.macMode == .off && home.shownMode == nil && !home.padHere, "remembered, but not shown when it is gone")
        do { // Only the exact version gets a check mark.
            plug(0x0239); check(home.padLine == 2 && ready(.factory) == false && ready(.series) == false, "2.3.9 is not the retail firmware of this app")
            plug(0x0521 + 0x20); check(home.padVersion == 0x0541 && ready(.series) == nil && ready(.factory, wuchang: true) == false, "another 5.x is not confirmed")
            UserDefaults.standard.removeObject(forKey: "soldAsWuchang"); UserDefaults.standard.removeObject(forKey: "padVersion")
            UserDefaults.standard.set(5, forKey: "padLine"); UserDefaults.standard.set("on", forKey: "macMode"); check(Home().padVersion == 0x0544, "from an older version of the app")
            UserDefaults.standard.set("off", forKey: "macMode"); check(Home().padVersion == nil, "not known exactly"); UserDefaults.standard.removeObject(forKey: "padLine")
        }
        do { // The picture follows what is connected.
            for key in ["look", "painted", "colour"] { UserDefaults.standard.removeObject(forKey: key) }
            let window = Home(goals: [.series])
            func see(_ devices: (UInt16, UInt16)...) -> String? {
                let found = devices.enumerated().map { USBDevice(id: UInt64($0.offset + 1), product: $0.element.0, revision: $0.element.1) }
                window.glance { found }; _ = window.refresh(scan: { found }); return window.cover ?? window.edition?.cover
            }
            check(see((0x109B, 0x0544)) == "Black" && see((0x1022, 0x0544)) == "Black", "the controller tells it for a second, then it is remembered")
            check(see((0x1004, 0x0521)) == "Black", "the first number of a dongle proves nothing"); check(see() == "Black", "nothing connected: the last one")
            check(see((0x10C1, 0x0521)) == "Purple" && see((0x1004, 0x0521)) == "White", "the dongle took the numbers of two controllers")
            check(see((0x1003, 0x0544), (0x10A8, 0x0521)) == "White" && see((0x1022, 0x0544), (0x10A8, 0x0521)) == "White", "the controller on the cable comes first")
            check(see((0x10A8, 0x0521)) == "WuchangFallenFeathers" && see((0x10A9, 0x0619)) == "WuchangFallenFeathers", "the Xbox 360 mode tells no colour")
            for look in ["Black", "Blue"] { window.look = look; check(see((0x1003, 0x0544)) == "White" && see((0x1022, 0x0544)) == "White" && see() == "White", "a choice does not change the picture") }
            check(Home().look == nil, "an old choice without a number is dropped"); window.look = "Black"; check(Home().look == "Black", "the other is kept")
            window.didPaint("Black"); check(see((0x1022, 0x0544)) == "Black", "a written colour does"); window.look = nil
            check(Set(Look.writable.map(\.id)) == Set(Numbers.known.keys), "only colours that can be written are offered")
            for (look, numbers) in Numbers.known { check(Edition.dongleColour([USBDevice(id: 1, product: numbers.dongle, revision: 0x0521)]) == look, "\(look) through the dongle") }
        }
        do { // On the cable, unplugged, plugged in again.
            let pad = USBDevice(id: 1, product: 0x1022, revision: 0x0544), window = Home(goals: [.series]), start = Date()
            check(window.padReady == nil, "nothing connected")
            window.glance { [pad] }; _ = window.refresh(at: start, scan: { [pad] }); check(window.padReady == true, "5.4.4 on the cable")
            _ = window.refresh(at: start + 1, scan: { [] }); check(window.padReady == nil, "unplugged")
            let other = USBDevice(id: 2, product: 0x1022, revision: 0x0244); window.glance { [other] }; _ = window.refresh(at: start + 2, scan: { [other] }); check(window.padReady == false, "2.4.4 on the cable")
        }
        check(MacMode.of(transport: "Bluetooth", vendor: 0x45E, product: 0x2FD, name: "Xbox Bluetooth Gamepad ") == .on, "the changed mode")
        check(MacMode.of(transport: "Bluetooth", vendor: 0x45E, product: 0x2FD, name: "Xbox Wireless Controller") == nil, "a real Xbox controller")
        check(MacMode.of(transport: "USB", vendor: 0x3537, product: 0x1022, name: "GameSir-G7 Pro") == nil && MacMode.of(transport: "Bluetooth", vendor: 1, product: 1, name: "GameSir-G7 Pro") == .off, "the stock mode")
        for key in ["look", "painted", "colour", "macMode", "retailPad", "padLine", "padVersion"] { UserDefaults.standard.removeObject(forKey: key) }
    }
    enum CocoaErrorStub: Error, Equatable { case full }

    /// The firmware of an ordinary G7 Pro in the second area, there and back. RETAIL is the vendor's file.
    static func retail(_ start: [UInt8], _ firmware: Firmware, _ part: Int, _ of: Int) throws {
        let stock = Flash.program(start, .second)!, sold: [UInt8]
        if firmware.name == "5.4.4" {
            guard let path = ProcessInfo.processInfo.environment["RETAIL"] else { return print("The retail firmware is not checked: no file") }
            let data = try Data(contentsOf: URL(fileURLWithPath: path)); var damaged = data; damaged[5000] ^= 1
            check(Firmware.Retail.program(damaged) == nil && Firmware.Retail.program(Data()) == nil, "another file refused")
            sold = Firmware.Retail.program(data)!
        } else {
            let body = Array(stock[32..<0x60000]); var head = [UInt8](repeating: 0, count: 32)
            head.replaceSubrange(4..<8, with: Codec.le(UInt32(Codec.crc16(body)))); head.replaceSubrange(8..<12, with: Codec.le(UInt32(body.count)))
            sold = Codec.scramble(Codec.le(Codec.crc16(Array(head[2...]))) + head[2...], key: 0xFFFF) + body
        }
        var known = firmware; known.retail = Codec.sha256(sold)
        check(firmware.name != "5.4.4" || known.retail == firmware.retail, "the known retail firmware")
        func finished(_ flash: [UInt8], xbox: Bool = false, retail: [UInt8]? = nil) -> FakeController {
            let device = FakeController(flash); try! use(device, known, xbox: xbox, retail: retail); return device
        }
        let done = finished(start, retail: sold)
        check(Flash.program(done.flash, .first) == stock && Flash.program(done.flash, .second) == sold, "the retail firmware starts, 5.4.4 is spare")
        check(done.flash[..<0x11000] == start[..<0x11000] && done.flash[0xFC000...] == start[0xFC000...], "loader and settings stay")
        check(finished(done.flash, retail: sold).changes == 0, "nothing left to do")
        let on = finished(start, xbox: true).flash
        check(finished(done.flash, xbox: true).flash == on, "from retail to the Xbox mode"); check(finished(on, retail: sold).flash == done.flash, "from the Xbox mode to retail")
        check(finished(done.flash).flash == finished(on).flash, "from retail to 5.4.4")
        var wrong = sold; wrong[100] ^= 1
        fails("another program", Switch.Failure.missing) { _ = try Switch(firmware: known, files: [wrong]).next(.retail, over: start) }
        for (from, xbox, goal) in [(on, false, sold), (done.flash, true, nil)] as [([UInt8], Bool, [UInt8]?)] {
            let whole = finished(from, xbox: xbox, retail: goal)
            for cut in Set(stride(from: 1, through: whole.changes, by: 23)).union([1, whole.changes - 1, whole.changes]).sorted() where cut % of == part {
                let device = FakeController(from); device.cutAt = cut; device.torn = cut % 3
                do { try use(device, known, xbox: xbox, retail: goal); fatalError("FAIL: cut \(cut) ignored") } catch {}
                check(Flash.program(device.flash, .first) == stock, "the spare is intact after \(cut)")
                check(finished(device.flash, xbox: xbox, retail: goal).flash == whole.flash, "retail: repeat after \(cut)")
            }
        }
    }

    static func interruptions(_ start: [UInt8], _ firmware: Firmware, _ part: Int, _ of: Int) throws {
        let stock = Flash.program(start, .second)!, edited = firmware.edited(stock)!
        check(Codec.sha256(stock) == firmware.program, "stock firmware in the second area")
        check(zip(stock, edited).enumerated().filter { $1.0 != $1.1 }.map(\.offset).allSatisfy { $0 < 8 || firmware.edits.map(\.offset).contains($0) }, "only the edits and checksums differ")

        // The other starting point: the stock firmware runs from the first area.
        var first = start
        first.replaceSubrange(Flash.Area.first.sectors, with: repeatElement(0xFF, count: Flash.Area.first.sectors.count))
        first.replaceSubrange(0x11000..<0x11000 + stock.count, with: stock)
        first.replaceSubrange(0x86F00..<0x86F50, with: repeatElement(0, count: 0x50))

        func finished(_ flash: [UInt8], xbox: Bool) -> [UInt8] {
            let device = FakeController(flash); try! use(device, firmware, xbox: xbox); return device.flash
        }
        let on = finished(start, xbox: true), off = finished(on, xbox: false)
        check(Flash.program(on, .first) == stock && Flash.program(on, .second) == edited, "Xbox mode beside the spare")
        if firmware.program == Firmware.wuchang544.program { // This exact area runs on a real controller.
            check(Codec.sha256(Array(on[0x86000..<0xFC000])) == "eb6d3a5ac395a3437ddfaf481f472c7fe0d2ef4b87194b9eb4c454014ee1c004", "the proven result")
        }
        check(Flash.program(off, .first) == stock && Flash.program(off, .second) == stock, "stock firmware twice")
        check(finished(first, xbox: true) == on, "the same result from the first area")

        for (name, from, xbox) in [("on", start, true), ("off", on, false), ("on again", off, true), ("from the first area", first, true)] {
            let whole = FakeController(from); try use(whole, firmware, xbox: xbox)
            let total = whole.changes
            check(whole.flash[..<0x11000] == from[..<0x11000] && whole.flash[0xFC000...] == from[0xFC000...], "loader and settings stay")
            let points = Set(Array(stride(from: 1, through: total, by: total > 200 ? 29 : 1)) + Array(max(1, total - 40)...total)).sorted()
            for (index, cut) in points.enumerated() where index % of == part {
                for torn in 0..<3 {
                    let device = FakeController(from); device.cutAt = cut; device.torn = torn
                    do { try use(device, firmware, xbox: xbox); fatalError("FAIL: cut \(cut) ignored") } catch {}
                    let a = Flash.program(device.flash, .first), b = Flash.program(device.flash, .second)
                    check(a != nil || b != nil, "\(name): a complete firmware after \(cut)/\(torn)")
                    check((a == nil || a == stock) && (b == nil || b == stock || b == edited), "\(name): nothing half-written is complete")
                    check(device.flash[..<0x11000] == from[..<0x11000] && device.flash[0xFC000...] == from[0xFC000...], "loader and settings after a cut")
                    check(finished(device.flash, xbox: xbox) == whole.flash, "\(name): repeat after \(cut)/\(torn)")
                    let back = finished(device.flash, xbox: false)
                    check(Flash.program(back, .first) == stock && Flash.program(back, .second) == stock, "\(name): way back after \(cut)/\(torn)")
                }
            }
            for change in points.suffix(12) where change % of == part {
                let wrong = FakeController(from); wrong.faultAt = change
                try? use(wrong, firmware, xbox: xbox)
                let lost = FakeController(from); lost.lostAt = (change, change % 2 == 0)
                try? use(lost, firmware, xbox: xbox)
                for device in [wrong, lost] {
                    let a = Flash.program(device.flash, .first), b = Flash.program(device.flash, .second)
                    check((a != nil || b != nil) && (a == nil || a == stock) && (b == nil || b == stock || b == edited), "\(name): fault at \(change)")
                }
            }
        }
    }

    /// The same memory with another version and product in every loader copy.
    static func labelled(_ flash: [UInt8], _ version: String, _ product: String, copies: [Int] = Flash.loaders) -> [UInt8] {
        var flash = flash
        for base in copies {
            var clear = Array(flash[base..<base + 32])
            clear.replaceSubrange(4..<8, with: Array(version.utf8)); clear.replaceSubrange(16..<32, with: Array(product.utf8) + [0] + [UInt8](repeating: 0xFF, count: 15 - product.utf8.count))
            let plain = Codec.scramble(clear, key: 0xFFFF)
            clear.replaceSubrange(0..<2, with: Codec.scramble(Codec.le(Codec.crc16(Array(plain[2...]))), key: 0xFFFF))
            flash.replaceSubrange(base..<base + 32, with: clear)
        }
        return flash
    }

    /// Controllers of other people: made as an ordinary or a Wuchang one, any version of either line, in either area.
    static func strangers(_ start: [UInt8], _ part: Int, _ of: Int) throws {
        guard let path = ProcessInfo.processInfo.environment["RETAIL"], Codec.sha256(Flash.program(start, .second)!) == Firmware.wuchang544.program else { return }
        let wuchang = Flash.program(start, .second)!, sold = Firmware.Retail.program(try Data(contentsOf: URL(fileURLWithPath: path)))!, line2 = Firmware.retail244
        let on5 = Firmware.wuchang544.edited(wuchang)!, on2 = line2.edited(sold)!
        // The changed instructions of 2.4.4, read in its decoded program.
        let old = Firmware.decoded(sold), new = Firmware.decoded(on2)
        func at(_ program: [UInt8], _ offset: Int) -> [UInt8] { Array(program[offset..<offset + 2]) }
        check([0xC216, 0xC25E, 0xC270].map { at(old, $0) } == [[0x44, 0x23], [0x59, 0x28], [0x40, 0x23]] && [0xC216, 0xC25E, 0xC270].map { at(new, $0) } == [[0x44, 0x25], [0x49, 0x20], [0x40, 0x25]], "2.4.4: mode 5 in all three places")
        check(zip(old[32...], new[32...]).filter { $0 != $1 }.count == 4 && line2.restored(on2) == sold && line2.edited(on2) == nil, "four bytes, and the way back")
        // A version no file is known for.
        func unknown(_ program: [UInt8]) -> [UInt8] {
            var bytes = program, head = Codec.scramble(Array(program[..<32]), key: 0xFFFF)
            bytes[0x7000] ^= 1
            head.replaceSubrange(4..<8, with: Codec.le(UInt32(Codec.crc16(Array(bytes[32...]))))); head.replaceSubrange(0..<2, with: Codec.le(Codec.crc16(Array(head[2...]))))
            bytes.replaceSubrange(..<32, with: Codec.scramble(head, key: 0xFFFF)); return bytes
        }
        func memory(_ first: [UInt8]?, _ second: [UInt8]?, _ version: String, _ product: String) -> [UInt8] {
            var flash = labelled(start, version, product)
            for area in Flash.Area.allCases { flash.replaceSubrange(area.sectors, with: repeatElement(0xFF, count: area.sectors.count)) }
            if let first { flash.replaceSubrange(0x11000..<0x11000 + first.count, with: first) }
            if let second { flash.replaceSubrange(0x86F00..<0x86F00 + second.count, with: second) }
            return flash
        }
        let odd2 = unknown(sold), odd5 = unknown(wuchang), files = Switch(files: [sold, wuchang])
        func press(_ target: Helper.Target, _ device: FakeController) throws { try Helper.perform(target, session: open(device), switcher: files, save: { _ in }, willWrite: {}, log: { _ in }) }
        var number = 0
        for (name, first, second, version, product, made) in [
            ("2.4.4 first", sold, nil, "2.44", "JS_3103_DV", 2), ("2.4.4 second", nil, sold, "2.44", "JS_3103_DV", 2), ("2.3.9 first", odd2, nil, "2.39", "JS_3103_DV", 2),
            ("2.3.9 second", nil, odd2, "2.39", "JS_3103_DV", 2), ("both 2.x", odd2, sold, "2.39", "JS_3103_DV", 2), ("5.2.1 first", odd5, nil, "5.21", "JS_3103_U_DV", 5),
            ("5.2.1 second", nil, odd5, "5.21", "JS_3103_U_DV", 5), ("5.4.4 second", nil, wuchang, "5.44", "JS_3103_U_DV", 5), ("two unknown", odd5, unknown(odd5), "5.21", "JS_3103_U_DV", 5),
            ("2.4.4 on Wuchang", wuchang, sold, "5.44", "JS_3103_U_DV", 2)] as [(String, [UInt8]?, [UInt8]?, String, String, Int)] {
            let from = memory(first, second, version, product), known = [sold, wuchang, on2, on5, first, second].compactMap { $0 }
            for (target, wanted, line) in [(.xbox, made == 2 ? on2 : on5, made), (.off, made == 2 ? sold : wuchang, made), (.both, on5, 5), (.stock, wuchang, 5), (.retail, sold, 2)] as [(Helper.Target, [UInt8], Int)] {
                number += 1
                guard number % of == part else { continue }
                let whole = FakeController(from); try press(target, whole)
                func starts(_ flash: [UInt8]) -> [UInt8]? { Flash.program(flash, .second) ?? Flash.program(flash, .first) }
                check(starts(whole.flash) == wanted && files.line(whole.flash) == line, "\(name) > \(target)")
                check(whole.flash[..<0x11000] == from[..<0x11000] && whole.flash[0xFC000...] == from[0xFC000...] && Flash.program(whole.flash, .first) != nil, "\(name) > \(target): loader, settings and a spare")
                let changes = whole.changes; try press(target, whole); check(whole.changes == changes, "\(name) > \(target): nothing left")
                if whole.changes > 0 { // Pulled out at any moment.
                    for cut in Set([1, whole.changes / 3, whole.changes / 2, whole.changes - 1, whole.changes]).filter({ $0 > 0 }) {
                        let device = FakeController(from); device.cutAt = cut; device.torn = cut % 3
                        do { try press(target, device); fatalError("FAIL: cut \(cut) ignored") } catch {}
                        check(starts(device.flash).map(known.contains) == true, "\(name) > \(target): a complete firmware after \(cut)")
                        let again = FakeController(device.flash); try press(target, again); check(starts(again.flash) == wanted, "\(name) > \(target): repeated after \(cut)")
                    }
                }
                // On and off again, and to a console and back.
                try press(.xbox, whole); try press(.off, whole); check(starts(whole.flash) == (line == 2 ? sold : wuchang), "\(name) > \(target) > on > off")
                try press(.both, whole); try press(.retail, whole); check(starts(whole.flash) == sold, "\(name) > \(target) > Xbox > retail")
            }
        }
        guard part == 0 else { return }
        // Without files only what the controller holds can be used.
        for (target, flash) in [(.both, memory(nil, sold, "2.44", "JS_3103_DV")), (.xbox, memory(odd2, nil, "2.39", "JS_3103_DV"))] as [(Helper.Target, [UInt8])] { fails("no file", Switch.Failure.missing) { _ = try Switch().next(target, over: flash) } }
        var blank = memory(nil, sold, "2.44", "JS_3103_DV"); blank.replaceSubrange(0x10000..<0x11000, with: repeatElement(0xFF, count: 0x1000))
        check(try files.next(.xbox, over: blank) != nil, "a blank third loader copy"); blank[0x10010] = 0
        fails("a damaged loader copy", Switch.Failure.device) { _ = try files.next(.xbox, over: blank) }
        check(Firmware.Wuchang.matches(Data(wuchang)) && !Firmware.Wuchang.matches(Data(on5)) && !Firmware.Wuchang.matches(Data(start)), "only the unchanged program is taken as a file")
    }

    static func refusals(_ start: [UInt8], _ firmware: Firmware) throws {
        let stock = Flash.program(start, .second)!
        func plan(_ flash: [UInt8], _ firmware: Firmware? = nil, original: Firmware) throws { _ = try Switch(firmware: firmware ?? original).next(.both, over: flash) }
        func refused(_ name: String, _ expected: Switch.Failure, _ flash: [UInt8], _ other: Firmware? = nil) {
            fails(name, expected) { try plan(flash, other, original: firmware) }
        }
        for base in Flash.loaders { var flash = start; flash[base + 0x40] ^= 1; refused("another loader", .device, flash) }
        refused("wrong size", .device, Array(start.dropLast()))
        var flash = start; flash[0x90000] ^= 1
        refused("damaged firmware", .firmware, flash)
        refused("unknown firmware", .missing, start, Firmware(name: "", version: firmware.version, product: firmware.product, loader: firmware.loader, program: "0", edits: firmware.edits))
        for (version, product) in [("6.37", "JS_3103_U_DV"), ("5.42", "JS_3103_DV"), ("2.44", "JS_3103_U_DV"), ("5.44", "JS_SL3101"), ("1.18", "G7SE_PLUS")] {
            refused("\(product) \(version)", .device, labelled(start, version, product))
        }
        refused("unexpected byte", .missing, start, Firmware(name: "", version: firmware.version, product: firmware.product, loader: firmware.loader, program: firmware.program,
                                                              edits: firmware.edits.map { .init(offset: $0.offset, old: $0.old ^ 1, new: $0.new) }))
        // Another complete firmware in the free area.
        var foreign = stock, header = Codec.scramble(Array(stock[..<32]), key: 0xFFFF)
        foreign[0x5000] ^= 1
        header.replaceSubrange(4..<8, with: Codec.le(UInt32(Codec.crc16(Array(foreign[32...]))))); header.replaceSubrange(0..<2, with: Codec.le(Codec.crc16(Array(header[2...]))))
        foreign.replaceSubrange(0..<32, with: Codec.scramble(header, key: 0xFFFF))
        flash = start; flash.replaceSubrange(0x11000..<0x11000 + foreign.count, with: foreign)
        check(Flash.program(flash, .first) != nil, "the other firmware is complete")
        do { // It is not proven, so the known one takes its place while the other runs.
            let device = FakeController(flash); try use(device, firmware, xbox: true)
            check(Flash.program(device.flash, .first) == stock && Flash.program(device.flash, .second) == firmware.edited(stock), "another firmware beside it is replaced")
        }
        flash = start; flash.replaceSubrange(0x11000..<0x11000 + stock.count, with: stock); flash.replaceSubrange(0x86F00..<0x86F00 + foreign.count, with: foreign)
        do {
            let device = FakeController(flash); try use(device, firmware, xbox: true)
            check(Flash.program(device.flash, .first) == stock && Flash.program(device.flash, .second) == firmware.edited(stock), "another firmware that runs is replaced")
        }

        do { // The session's own limits.
            let device = FakeController(start), session = try open(device), permit = session.permit(for: .second), page = [UInt8](repeating: 0, count: 256)
            for address in [0, 0x1000, 0x10000, 0x11000, 0x85000, 0xFC000, 0xFF000, 0x100000, 0x86001] {
                fails("erase \(address)", BootSession.Failure.range) { try session.erase(address, permit: permit) }
                fails("write \(address)", BootSession.Failure.range) { try session.program(address, page, permit: permit) }
            }
            check(device.changes == 0, "refused before traffic")
        }
        do {
            let device = FakeController(start); device.name = "BR25"
            fails("another chip", BootSession.Failure.notBootMode) { _ = try open(device) }
            device.name = "BR23"; device.flashID = 0x15
            do { _ = try open(device); fatalError("FAIL: another flash") } catch { check(device.changes == 0, "another flash") }
            let session = BootSession(link: FakeController(start)); try session.identify()
            fails("another reader", BootSession.Failure.reader) { try session.start(reader: reader) }
        }
        do { // The memory is not what was planned, or the spare is missing.
            let run = try Switch(firmware: firmware).next(.both, over: start)!, device = FakeController(start), session = try open(device)
            device.flash[0xFC010] ^= 1
            fails("changed since reading", Writer.Failure.changed) { try Writer(session: session).run(run) }
            fails("no spare", Writer.Failure.unsafe) { try Writer(session: session).run(.init(area: .second, current: start, target: start)) }
            check(device.changes == 0, "nothing written")
            let wide = FakeController(start); wide.eraseSize = 0x10000
            do { try use(wide, firmware, xbox: true); fatalError("FAIL: wide erase") } catch { check(Flash.program(wide.flash, .second) == stock && wide.flash[..<0x11000] == start[..<0x11000] && wide.flash[0x86000...] == start[0x86000...], "stopped with the loader and the running firmware intact") }
        }
        try wide(start, firmware)
        try order(start, firmware)
        var lines: [String] = []
        let device = FakeController(start); try use(device, firmware, xbox: true) { lines.append($0) }
        check(lines.compactMap(Job.event).compactMap { if case .step(let step) = $0 { return step } else { return nil } } == ["read", "spare", "verify", "switch", "verify"], "steps for the window")
        lines = []; let changes = device.changes; try use(device, firmware, xbox: true) { lines.append($0) }
        check(lines.last == "== nothing" && device.changes == changes, "nothing to do")
    }

    /// A chip that erases more than one sector at a time: writing stops in the middle of the area, and nothing beside it changes.
    static func wide(_ start: [UInt8], _ firmware: Firmware) throws {
        let stock = Flash.program(start, .second)!
        func write(_ device: FakeController) throws { // The stock program comes from a file, as in the app.
            try Helper.perform(.both, session: open(device), switcher: Switch(firmware: firmware, files: [stock]), save: { _ in }, willWrite: {}, log: { _ in })
        }
        // The longest complete program that ends in the 64 KB block where the second area begins.
        let length = 0x71000; var body = [UInt8](repeating: 0x5A, count: length); for index in body.indices { body[index] = UInt8(truncatingIfNeeded: index &* 29 ^ index >> 9) }
        var head = Codec.scramble(Array(stock[..<32]), key: 0xFFFF)
        head.replaceSubrange(4..<8, with: Codec.le(UInt32(Codec.crc16(body)))); head.replaceSubrange(8..<12, with: Codec.le(UInt32(length))); head.replaceSubrange(0..<2, with: Codec.le(Codec.crc16(Array(head[2...]))))
        let long = Codec.scramble(head, key: 0xFFFF) + body
        func second(_ first: [UInt8]) -> [UInt8] {
            var flash = start; flash.replaceSubrange(0x11000..<0x86000, with: repeatElement(0xFF, count: 0x75000)); flash.replaceSubrange(0x11000..<0x11000 + first.count, with: first)
            flash.replaceSubrange(0x86F00..<0x87000, with: repeatElement(0, count: 256)); flash[0xF1000] = 0; flash[0xFBFFF] = 0
            check(Flash.program(flash, .first) == first && Flash.program(flash, .second) == nil, "only the first program is complete"); return flash
        }
        for (name, area, flash) in [("first", .first, start), ("second", .second, second(stock)), ("second, long neighbour", .second, second(long))] as [(String, Flash.Area, [UInt8])] {
            let mine = area.sectors, other: Flash.Area = area == .first ? .second : .first, neighbour = Flash.program(flash, other)
            func beside(_ device: FakeController) -> Bool { device.flash[..<mine.lowerBound] == flash[..<mine.lowerBound] && device.flash[mine.upperBound...] == flash[mine.upperBound...] && Flash.program(device.flash, other) == neighbour }
            check(area.probe % 0x10000 == 0 && mine.contains(area.probe) && mine.contains(area.probe + 0xFFFF), "the block is inside its area")
            for size in [0x2000, 0x4000, 0x8000, 0x10000] {
                let device = FakeController(flash); device.eraseSize = size
                fails("\(name), \(size)", Writer.Failure.wide) { try write(device) }
                check(beside(device) && Flash.program(device.flash, area) == nil && device.ops.filter { $0.kind == "E" }.count == 1, "\(name), \(size): stopped by the probe, the rest is untouched")
            }
            for size in [Flash.sector, 0x2000, 0x4000, 0x8000, 0x10000] { for cut in 1...3 { for torn in 0...2 { // The cable is pulled during the probe.
                let device = FakeController(flash); device.eraseSize = size; device.cutAt = cut; device.torn = torn
                do { try write(device); fatalError("FAIL: \(name): the cut was not noticed") } catch is FakeController.Unplugged {}
                check(beside(device), "\(name), \(size): cut \(cut).\(torn)")
                guard size == Flash.sector else { continue }
                let again = FakeController(device.flash); try write(again)
                check(Flash.program(again.flash, .second) == firmware.edited(stock), "\(name): the repeat finishes")
            } } }
        }
    }

    /// The rules that keep one complete firmware, each checked on its own.
    static func order(_ start: [UInt8], _ firmware: Firmware) throws {
        let stock = Flash.program(start, .second)!, edited = firmware.edited(stock)!, header = 0x86F00
        let proven = Firmware.wuchang544.edits.map { [Int($0.offset), Int($0.old), Int($0.new)] }
        check(proven == [[0xD42B, 0x06, 0x0A], [0xD441, 0x23, 0x25]], "the two proven bytes")
        check(firmware.restored(edited) == stock && firmware.restored(stock) == nil, "the edit can be undone")

        let ready = FakeController(start); try use(ready, firmware, xbox: true); try use(ready, firmware, xbox: false)
        let both = ready.flash
        func ordered(_ from: [UInt8], _ name: String, xbox: Bool = true) throws {
            let device = FakeController(from); try use(device, firmware, xbox: xbox)
            check(device.ops.prefix(4).map { "\($0.kind)\(String($0.address, radix: 16))" } == ["P86f00", "P90000", "E91000", "E86000"], "\(name): the area is switched off, the probe is made, then the header sector is erased")
            check(device.ops.last?.kind == "P" && device.ops.last?.address == header, "\(name): the header page is last")
            check(device.ops.filter { $0.address == header }.count == 2, "\(name): the header page is cleared once and written once")
            check(Flash.program(device.flash, .second) == (xbox ? edited : stock), "\(name): written")
        }
        try ordered(both, "switch")
        var damaged = both; damaged[0x90000] ^= 1 // The header page is right, the program is not.
        try ordered(damaged, "repair", xbox: false)

        let last = { () -> Int in let device = FakeController(both); try! use(device, firmware, xbox: true); return device.changes }()
        func result(_ prepare: (FakeController) -> Void) -> (FakeController, Error?) {
            let device = FakeController(both); prepare(device)
            do { try use(device, firmware, xbox: true); return (device, nil) } catch { return (device, error) }
        }
        var (device, error) = result { $0.faultAt = last }
        check(error as? Writer.Failure == .cleared && device.flash[header..<header + 256].allSatisfy { $0 == 0 }, "a bad header page is cleared: \(String(describing: error))")
        (device, error) = result { $0.lostAt = (last, false) }
        check(error == nil && Flash.program(device.flash, .second) == edited, "only the last answer was lost")
        (device, error) = result { $0.lostAt = (last, true) }
        check(error as? Writer.Failure == .cleared, "the last page was lost: \(String(describing: error))")
        device = FakeController(start); device.faultAt = 5; error = nil // In the first of many sectors.
        do { try use(device, firmware, xbox: true) } catch let failure { error = failure }
        guard case .verify? = error as? Writer.Failure else { fatalError("FAIL: a bad page: \(String(describing: error))") }
        check(!device.ops.contains { $0.address >= 0x12000 && $0.address < 0x20000 }, "stopped at the first bad sector")
        (device, error) = result { $0.strayAt = 3 }
        check(error as? Writer.Failure == .other(0xFC010) && Flash.program(device.flash, .second) == nil, "the full check comes before the header page")
        (device, error) = result { $0.badRead = Flash.size / 256 + 9 }
        if case .mismatch? = error as? Helper.Failure { check(device.changes == 0, "two reads must agree") } else { fatalError("FAIL: second read: \(String(describing: error))") }

        struct Full: Error {}
        let unsaved = FakeController(start)
        do { try Helper.perform(.both, session: open(unsaved), switcher: Switch(firmware: firmware), save: { _ in throw Full() }, willWrite: {}, log: { _ in }); fatalError("FAIL: no copy") } catch is Full {}
        check(unsaved.changes == 0, "nothing is written without a copy")
        var copies = 0
        try Helper.perform(.both, session: open(unsaved), switcher: Switch(firmware: firmware), save: { copies += 1; check($0 == start, "the copy") }, willWrite: { check(copies == 1, "the copy comes first") }, log: { _ in })
        check(copies == 1, "one copy")

        // Only the edited firmware is left.
        var alone = both; alone.replaceSubrange(0x11000..<0x11100, with: repeatElement(0, count: 256))
        alone.replaceSubrange(header..<header + edited.count, with: edited)
        let rescued = FakeController(alone); try use(rescued, firmware, xbox: false)
        check(Flash.program(rescued.flash, .first) == stock && Flash.program(rescued.flash, .second) == stock, "the way back without a spare")
    }

    /// Files that the helper writes for the owner.
    static func files() throws {
        let manager = FileManager.default, folder = manager.temporaryDirectory.appendingPathComponent("2bytes-test-\(getpid())")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true); defer { try? manager.removeItem(at: folder) }
        let image = [UInt8](repeating: 7, count: 5000), name = "G7Pro-\(Codec.sha256(image).prefix(12))"
        func list() throws -> [String] { try manager.contentsOfDirectory(atPath: folder.path).sorted() }
        try Helper.save(image, in: folder); try Helper.save(image, in: folder)
        check(try list() == [name + ".bin"], "one copy")
        check((try manager.attributesOfItem(atPath: folder.path + "/\(name).bin")[.posixPermissions] as? Int) == 0o600, "private")
        try Data([1]).write(to: folder.appendingPathComponent(name + ".bin")); try Helper.save(image, in: folder)
        check(try list() == [name + "-2.bin", name + ".bin"], "a damaged copy is not trusted or replaced")
        let other = folder.appendingPathComponent("other"); try Data([2]).write(to: other)
        try manager.removeItem(at: folder.appendingPathComponent(name + ".bin")); try manager.removeItem(at: folder.appendingPathComponent(name + "-2.bin"))
        try manager.createSymbolicLink(at: folder.appendingPathComponent(name + ".bin"), withDestinationURL: other)
        do { try Helper.save(image, in: folder); fatalError("FAIL: link") } catch { check(try Data(contentsOf: other) == Data([2]), "a link is not followed") }
        let link = manager.temporaryDirectory.appendingPathComponent("2bytes-link-\(getpid())"); try manager.createSymbolicLink(at: link, withDestinationURL: folder); defer { try? manager.removeItem(at: link) }
        do { try Helper.save([1], in: link); fatalError("FAIL: linked folder") } catch { passed += 1 }
    }

    @MainActor static func window() async throws {
        func run(_ lines: [String], _ result: Result<Bool, Error> = .success(true)) async throws -> Model.Phase {
            let model = Model(hasReader: true) { _, report in
                lines.compactMap(Job.event).forEach(report)
                return try result.get()
            }
            model.start(.xbox); check(model.busy, "busy at once")
            for _ in 0..<5000 where model.busy { try await Task.sleep(for: .milliseconds(1)) }
            return model.phase
        }
        check(try await run(["CBW", "== step read", "== progress 0.5", "== done"]) == .done(changed: true), "done")
        check(try await run(["== nothing", "== done"]) == .done(changed: false), "nothing to do")
        check(try await run([], .success(false)) == .ready, "password refused")
        check(try await run(["== step connect", "== stopped"]) == .ready, "the wait was stopped")
        check(try await run(["== step switch", "== advice Совет", "== error Ошибка"]) == .failed("Ошибка", "Совет"), "the helper's own words")
        guard case .failed(_, let silent) = try await run(["== step switch", "== progress 0.3"]) else { fatalError("FAIL: a silent stop looks like success") }
        check(silent == Helper.advice(after: Writer.Failure.unsure, wrote: true), "a stop while writing")
        guard case .failed(_, let early) = try await run(["== step connect"], .failure(CocoaError(.fileNoSuchFile))) else { fatalError("FAIL: early stop") }
        check(early == Helper.advice(after: CocoaError(.fileNoSuchFile), wrote: false), "a stop before writing")
        check(Job.event("== progress x") == nil && Job.event("==done") == nil && Job.event("== other") == nil, "other lines")
        // The English texts hold no Russian ones. The language is a plain switch.
        let language = russian; russian = false
        for error in [Writer.Failure.unsure, .cleared, .unsafe, .changed, .verify(1), .other(1)] as [Error] + [Switch.Failure.device, .firmware, .missing] + [Helper.Failure.absent, .busy, .mismatch, .copy, .stopped] {
            let text = error.localizedDescription + Helper.advice(after: error, wrote: true) + Helper.advice(after: error, wrote: false)
            check(!text.unicodeScalars.contains { (0x400...0x4FF).contains($0.value) }, "English: \(text)")
        }
        russian = language
        let missing = Model(hasReader: false) { _, _ in fatalError("FAIL: started without the reader") }
        missing.start(.xbox); check(missing.phase == .ready, "needs the reader")
    }
}
