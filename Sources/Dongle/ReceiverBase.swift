import Foundation

/// Checksums of what must never change while the first area is written: the loader and the program
/// in the second area, the one a receiver goes back to. They come from a full copy, from a known
/// firmware file, or from the receiver itself while it runs that program.
struct ReceiverBase: Codable, Equatable {
    struct Part: Codable, Equatable {
        let start: Int, count: Int, sum: UInt16
        var range: Range<Int> { start..<start + count }
    }
    /// The loader and the second area.
    let kept: [Part]
    /// What starts after `undo`: the loader and the whole program.
    let way: [Part]
    /// The first 32 bytes of the program and all of it.
    let header: Part, whole: Part

    /// The second area up to the settings.
    static let area = ReceiverFlash.Area.second.rawValue..<ReceiverFlash.settings
    static func chunks(_ range: Range<Int>) -> [Range<Int>] {
        stride(from: range.lowerBound, to: range.upperBound, by: 0x1000).map { $0..<min($0 + 0x1000, range.upperBound) }
    }

    init(copy: [UInt8], program: ReceiverImage) throws {
        let back = Self.area.lowerBound..<Self.area.lowerBound + program.program.count
        guard back.upperBound <= Self.area.upperBound, Array(copy[back]) == program.program else { throw ReceiverSwitch.Failure.copy }
        func parts(_ ranges: [Range<Int>]) -> [Part] { ranges.flatMap(Self.chunks).map { Part(start: $0.lowerBound, count: $0.count, sum: FlashCRC.of(copy[$0])) } }
        kept = parts([0..<ReceiverSwitch.area.lowerBound, Self.area]); way = parts([0..<ReceiverSwitch.area.lowerBound, back])
        header = Part(start: back.lowerBound, count: 32, sum: FlashCRC.of(copy[back.prefix(32)])); whole = Part(start: back.lowerBound, count: back.count, sum: FlashCRC.of(copy[back]))
    }

    /// The loader without its header, which carries the version a receiver was made with.
    init(known image: ReceiverImage) {
        let loader = ReceiverFlash.loaderBase + 32, start = Self.area.lowerBound, program = image.program
        let parts = Self.chunks(loader..<ReceiverSwitch.area.lowerBound).map { Part(start: $0.lowerBound, count: $0.count, sum: FlashCRC.of(image.mainLoader[$0])) }
            + Self.chunks(0..<program.count).map { Part(start: start + $0.lowerBound, count: $0.count, sum: FlashCRC.of(program[$0])) }
        kept = parts; way = parts
        header = Part(start: start, count: 32, sum: FlashCRC.of(program[..<32])); whole = Part(start: start, count: program.count, sum: FlashCRC.of(program[...]))
    }

    /// Reads only. The receiver must be running from the second area: its loader has checked that program.
    init(reading session: GipSession) throws {
        func read(_ range: Range<Int>) throws -> Part { try Part(start: range.lowerBound, count: range.count, sum: session.checksum(address: UInt32(range.lowerBound), length: UInt32(range.count))) }
        kept = try [0..<ReceiverSwitch.area.lowerBound, Self.area].flatMap(Self.chunks).map(read); way = kept
        header = try read(Self.area.lowerBound..<Self.area.lowerBound + 32); whole = try read(Self.area)
    }

    /// Reads only. The first of `known` that lies in the second area.
    static func find(_ known: [ReceiverBase], _ session: GipSession) throws -> ReceiverBase? {
        guard let first = known.first else { return nil }
        let sum = try session.checksum(address: UInt32(first.header.start), length: UInt32(first.header.count))
        var read: [Int: UInt16] = [:] // Every request takes 0.1 s.
        for base in known where base.header.sum == sum {
            let whole = try read[base.whole.count] ?? session.checksum(address: UInt32(base.whole.start), length: UInt32(base.whole.count))
            read[base.whole.count] = whole
            if whole == base.whole.sum { return base }
        }
        return nil
    }

    // MARK: Kept on this Mac, so a receiver can go back later.

    private static let prefix = "dongle-base-"
    func save(in folder: URL) throws {
        let url = folder.appendingPathComponent(Self.prefix + String(format: "%04X%04X.json", header.sum, whole.sum))
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
        chmod(url.path, 0o600)
    }
    static func saved(in folder: URL) -> [ReceiverBase] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "json" }.sorted { $0.path < $1.path }
            .compactMap { try? JSONDecoder().decode(ReceiverBase.self, from: Data(contentsOf: $0)) }.filter(\.sound)
    }
    /// A damaged file must not vouch for a program.
    private var sound: Bool {
        header.range == Self.area.lowerBound..<Self.area.lowerBound + 32 && whole.range == Self.area && kept == way
            && kept.map(\.range) == [0..<ReceiverSwitch.area.lowerBound, Self.area].flatMap(Self.chunks)
    }
}

/// For a receiver whose only program is in the first area. Puts a known program into the second one,
/// proves it complete, and only then clears the header of the running one. At every moment at least
/// one complete program is there. Afterwards the first area is free for `ReceiverSwitch`.
struct ReceiverMove {
    let program: ReceiverImage
    /// The Xbox 360 program. A receiver that runs it leaves this USB mode, so it is refused, however long the connection lasts.
    let refused: ReceiverImage
    let session: GipSession
    /// For the second area, and for the header of the first.
    let permit: WritePermit, header: WritePermit

    func run(report: (ReceiverSwitch.Event) -> Void = { _ in }) throws {
        typealias Failure = ReceiverSwitch.Failure
        func log(_ text: String) { report(.step(text)) }
        log(t("Проверяю донгл", "Checking the dongle"))
        guard try ReceiverUpdate(image: program, session: session).inspect() == .first else { throw Failure.running }
        let start = ReceiverBase.area.lowerBound, range = start..<start + program.program.count
        guard range.upperBound <= ReceiverBase.area.upperBound else { throw Failure.copy }
        func sum(_ range: Range<Int>) throws -> UInt16 { try session.checksum(address: UInt32(range.lowerBound), length: UInt32(range.count)) }
        let zeros = [UInt8](repeating: 0, count: 32), old = ReceiverSwitch.area.lowerBound..<ReceiverSwitch.area.lowerBound + 32
        let running = try sum(old)
        if running == GipCodec.crc16(zeros) { throw Failure.stopped }
        if running == GipCodec.crc16(refused.program[..<32]) { throw Failure.single }
        // The loader and the running program, as they are now.
        let kept = try ReceiverBase.chunks(0..<start).map { ($0, try sum($0)) }
        let second = try sum(start..<start + 32)
        let beside = start + 0x100..<start + 0x1000, next = try sum(beside)
        func intact() throws { for (range, before) in kept where try sum(range) != before { throw Failure.spread(range.lowerBound) } }
        func written(from first: Int) throws {
            for part in ReceiverBase.chunks(first..<range.upperBound) where try sum(part) != FlashCRC.of(program.program[(part.lowerBound - start)..<(part.upperBound - start)]) { throw Failure.mismatch(part.lowerBound) }
        }
        log(t("Записываю запасную прошивку. Это займёт около пяти минут", "Writing a spare firmware. This takes about five minutes"))
        report(.willWrite)
        let writer = GipRegionWriter(session: session, permit: permit)
        // Whatever lies in the second area does not run. It must not start half erased either.
        if ![zeros, [UInt8](repeating: 0xFF, count: 32)].contains(where: { GipCodec.crc16($0) == second }) { try session.change(.program(address: UInt32(start), bytes: zeros), permit: permit) }
        try writer.probe(0x60000)
        try intact()
        try writer.write(program.program, at: UInt32(start), largeErase: false, progress: { report(.progress($0)) }) { step in
            switch step {
            case .firstErase: // The running program lies right below. One request must erase one page.
                if let (range, before) = kept.last, try sum(range) != before { throw Failure.spread(range.lowerBound) }
                if try sum(beside) != next { throw Failure.spread(beside.lowerBound) }
            case .erased: try intact()
            case .allButFirstPage: try intact(); try written(from: start + 0x100)
            }
        }
        log(t("Проверяю записанное", "Checking what was written"))
        try written(from: start); try intact()
        // From here on the new program is complete.
        try session.change(.program(address: UInt32(old.lowerBound), bytes: zeros), permit: header)
        guard try sum(old) == GipCodec.crc16(zeros) else { throw Failure.mismatch(old.lowerBound) }
    }
}
