import Foundation

/// Moves 64-byte GIP packets. `receive` returns nil on timeout.
protocol GipLink: AnyObject {
    func send(_ packet: [UInt8]) throws
    func receive(timeout: TimeInterval) throws -> [UInt8]?
}

/// Marks links that cannot reach hardware. Only these may receive a write permit.
protocol SimulatedGipLink: GipLink {}

/// Required for every state-changing request. The only permit that accepts a physical link
/// covers the first program area of a receiver, and only its header for the way back.
struct WritePermit {
    fileprivate let link: ObjectIdentifier
    private var range: Range<UInt32> = 0..<0x10_0000
    private var restarts = true

    /// For `ReceiverSwitch`.
    static let firstArea: Range<UInt32> = 0x2B00..<0x40500
    static func firstArea(_ link: any GipLink, headerOnly: Bool) -> WritePermit {
        WritePermit(link: ObjectIdentifier(link), range: headerOnly ? 0x2B00..<0x2B20 : firstArea, restarts: false)
    }

    /// For `ReceiverMove`, up to the settings.
    static func secondArea(_ link: any GipLink) -> WritePermit {
        WritePermit(link: ObjectIdentifier(link), range: 0x40500..<0x7D000, restarts: false)
    }

    static func simulator(_ link: any SimulatedGipLink) -> WritePermit {
        WritePermit(link: ObjectIdentifier(link))
    }

    /// Only narrows: erase and write outside `limit` are refused afterwards.
    func limited(to limit: Range<UInt32>) -> WritePermit {
        var permit = self
        permit.range = range.clamped(to: limit)
        return permit
    }

    fileprivate func allows(_ command: GipRequest) -> Bool {
        func inside(_ start: UInt32, _ end: UInt64) -> Bool { start >= range.lowerBound && end <= UInt64(range.upperBound) }
        switch command {
        case .erase(let address, let unit): return inside(address, UInt64(address) + UInt64(unit.size))
        case .program(let address, let bytes): return inside(address, UInt64(address) + UInt64(bytes.count))
        case .allowRange(let start, let end): return restarts && inside(start, UInt64(end))
        case .reset: return restarts
        case .handshake, .identify, .result, .checksum: return true
        }
    }
}

final class GipSession {
    enum Failure: LocalizedError, Equatable {
        case noAcknowledgement(frame: Int)
        case noReply
        case unexpectedReply
        case device(Int32)
        case writeNotPermitted
        case notReady
        case checksum(address: UInt32)

        var errorDescription: String? {
            switch self {
            case .noAcknowledgement(let frame): return t("Устройство не подтвердило кадр \(frame) из 10.", "The device did not confirm frame \(frame) of 10.")
            case .noReply: return t("Устройство не ответило на запрос.", "The device did not answer.")
            case .unexpectedReply: return t("Устройство вернуло неожиданный ответ.", "The device gave an unexpected answer.")
            case .device(let code): return t("Устройство вернуло код \(code).", "The device returned code \(code).")
            case .writeNotPermitted: return t("Запись на это подключение не разрешена.", "Writing is not allowed on this connection.")
            case .notReady: return t("Сеанс не открыт или прерван. Подключите устройство заново.", "The session is closed. Plug the device in again.")
            case .checksum(let address):
                return String(format: t("Контрольная сумма по адресу 0x%05X не совпала.", "The checksum at 0x%05X does not match."), address)
            }
        }
    }

    struct Timing {
        var acknowledgement: TimeInterval = 1
        var reply: TimeInterval = 5
        var frameAttempts = 3
        var requestAttempts = 3
    }

    private enum State { case closed, open, failed }

    /// Gets every request without its data, and the first bytes of each reply.
    var note: (String) -> Void = { _ in }
    private let link: any GipLink
    private let timing: Timing
    private let clock: () -> UInt32
    private let nonce: () -> [UInt8]
    private let uniqueStamps: Bool
    private var state = State.closed
    private var key = GipCodec.sdkKey
    private var sequence: UInt8 = 0
    private var lastStamp: UInt32?
    private var parts: [UInt8: [UInt8]] = [:]
    /// Packets read after their time was up, during one request.
    private var late = 0

    init(link: any GipLink, timing: Timing = Timing(),
         clock: @escaping () -> UInt32 = GipSession.vendorClock,
         nonce: @escaping () -> [UInt8] = { (0..<16).map { _ in UInt8.random(in: 0...255) } },
         uniqueStamps: Bool = true) {
        self.uniqueStamps = uniqueStamps
        self.link = link
        self.timing = timing
        self.clock = clock
        self.nonce = nonce
    }

    /// 100 µs ticks from the vendor epoch, truncated to 32 bits.
    static func vendorClock() -> UInt32 {
        let fileTime = UInt64((Date().timeIntervalSince1970 + 11_644_473_600) * 10_000_000)
        return UInt32(truncatingIfNeeded: (fileTime - 0x1D6_16B3_6CAF_E657) / 1000)
    }

    // MARK: Requests documented as read-only

    func open() throws {
        guard state == .closed else { throw Failure.notReady }
        let nonce = nonce()
        let reply = try exchange(.handshake(nonce: nonce))
        guard reply.count >= 28, GipCodec.u32(reply, 0) == 1,
              GipCodec.u32(reply, 8) == GipCodec.toolID else { throw fail(.unexpectedReply) }
        key = GipCodec.crc16(nonce) ^ GipCodec.crc16(reply[12..<28])
        state = .open
    }

    /// The product and version, then the update mode and loader location, the last two bytes of the reply.
    func identify(firmwareKey: UInt16) throws -> (identity: GipIdentity, mode: UInt8, location: UInt8) {
        let reply = try request(.identify(firmwareKey: firmwareKey))
        guard reply.count == 268, GipCodec.u32(reply, 0) == 2 else { throw fail(.unexpectedReply) }
        try requireSuccess(reply)
        do { return (try GipIdentity(header: Array(reply[8..<40])), reply[266], reply[267]) }
        catch { throw fail(.unexpectedReply) }
    }

    func checksum(address: UInt32, length: UInt32) throws -> UInt16 {
        let reply = try request(.checksum(address: address, length: length))
        guard reply.count >= 10 else { throw fail(.unexpectedReply) }
        try requireSuccess(reply)
        return GipCodec.u16(reply, 8)
    }

    /// Tells the device that the update is over, as the vendor library does.
    func finish() throws {
        let reply = try request(.result)
        guard reply.count >= 8, GipCodec.u32(reply, 0) == 3 else { throw fail(.unexpectedReply) }
        try requireSuccess(reply)
    }

    // MARK: State-changing requests

    /// Sent once. A lost acknowledgement leaves the outcome unknown, so the session
    /// becomes unusable instead of repeating the request.
    func change(_ command: GipRequest, permit: WritePermit) throws {
        guard permit.link == ObjectIdentifier(link), permit.allows(command) else { throw Failure.writeNotPermitted }
        guard !command.isReadOnly else { throw Failure.unexpectedReply }
        guard state == .open else { throw Failure.notReady }
        _ = try exchange(command)
        if command == .reset { state = .failed }
    }

    // MARK: Transport

    private func request(_ command: GipRequest) throws -> [UInt8] {
        guard state == .open else { throw Failure.notReady }
        return try exchange(command)
    }

    private func requireSuccess(_ reply: [UInt8]) throws {
        let status = Int32(bitPattern: GipCodec.u32(reply, 4))
        guard status == 0 else { throw Failure.device(status) }
    }

    private func fail(_ failure: Failure) -> Failure {
        state = .failed
        return failure
    }

    private func exchange(_ command: GipRequest) throws -> [UInt8] {
        let payload = try command.payload()
        note("-> \(command.summary)")
        do {
            for attempt in 1...max(1, command.isReadOnly ? timing.requestAttempts : 1) {
                let stamp = nextStamp()
                parts = [:]; late = 0
                let block = try GipCodec.seal(.init(stamp: stamp, payload: payload), key: key)
                for (index, frame) in try GipCodec.frames(block).enumerated() {
                    try deliver(frame, number: index + 1)
                }
                guard command.expectsReply else { return [] }
                if let reply = try awaitReply(stamp: stamp) {
                    note("<- " + reply.prefix(10).map { String(format: "%02X", $0) }.joined())
                    return reply
                }
                if attempt == timing.requestAttempts { throw Failure.noReply }
            }
            throw Failure.noReply
        } catch {
            state = .failed
            throw error
        }
    }

    /// The device matches replies to requests by this value, so it must not repeat.
    private func nextStamp() -> UInt32 {
        var stamp = clock()
        if uniqueStamps, stamp == lastStamp { stamp &+= 1 }
        lastStamp = stamp
        return stamp
    }

    private func deliver(_ frame: [UInt8], number: Int) throws {
        for _ in 0..<max(1, timing.frameAttempts) {
            sequence = sequence == 255 ? 1 : sequence + 1
            try link.send(try GipCodec.envelope(frame, sequence: sequence))
            let deadline = ProcessInfo.processInfo.systemUptime + timing.acknowledgement
            while let inbound = try next(before: deadline) {
                if case .acknowledged(let index) = inbound, Int(index) == number { return }
                store(inbound)
            }
        }
        throw Failure.noAcknowledgement(frame: number)
    }

    private func awaitReply(stamp: UInt32) throws -> [UInt8]? {
        let deadline = ProcessInfo.processInfo.systemUptime + timing.reply
        while true {
            if parts.count == GipCodec.framesPerBlock {
                let block = (1...UInt8(GipCodec.framesPerBlock)).flatMap { parts[$0] ?? [] }
                parts = [:]
                if let packet = try? GipCodec.open(block, key: key), packet.stamp == stamp {
                    return packet.payload
                }
            }
            guard let inbound = try next(before: deadline) else { return nil }
            store(inbound)
        }
    }

    private func store(_ inbound: GipCodec.Inbound) {
        guard case .data(let index, let bytes) = inbound else { return }
        if index == 1 { parts = [:] }
        guard Int(index) == parts.count + 1 else { parts = [:]; return }
        parts[index] = bytes
    }

    /// An answer that is already there counts even if this process slept past the deadline. `systemUptime` ignores changes of the clock.
    private func next(before deadline: TimeInterval) throws -> GipCodec.Inbound? {
        while true {
            let left = deadline - ProcessInfo.processInfo.systemUptime
            if left <= 0 { late += 1 }
            guard late <= 64, let packet = try link.receive(timeout: max(0, left)) else { return nil }
            if let frame = GipCodec.unwrap(packet), let inbound = try? GipCodec.parse(frame: frame) {
                return inbound
            }
        }
    }
}

/// Erase, blank check, program, verify. The first page goes last, so an interrupted
/// write leaves the region without a valid header.
struct GipRegionWriter {
    let session: GipSession
    let permit: WritePermit

    enum Step: Equatable { case firstErase, erased, allButFirstPage }

    /// Proves in the middle of a free area that one request erases one page. A loader or a running program
    /// lies right below both areas, so this comes before the first erase there. `block` starts 64 KB of free memory.
    func probe(_ block: UInt32) throws {
        let zeros = [UInt8](repeating: 0, count: 0x100), page = block + 0x100
        try session.change(.program(address: block, bytes: zeros), permit: permit)
        try session.change(.erase(address: page, unit: .page), permit: permit)
        guard try session.checksum(address: block, length: 0x100) == GipCodec.crc16(zeros),
              try session.checksum(address: page, length: 0x100) == GipCodec.crc16(repeatElement(0xFF, count: 0x100)) else { throw ReceiverSwitch.Failure.wide }
    }

    /// `check` runs after the first erase request, after the whole erase and before the first
    /// page, and may stop the write.
    /// `progress` gets the finished share of the erase and write requests.
    func write(_ bytes: [UInt8], at address: UInt32, largeErase: Bool = true, progress: (Double) -> Void = { _ in }, check: (Step) throws -> Void = { _ in }) throws {
        guard !bytes.isEmpty, address % 0x100 == 0,
              UInt64(address) + UInt64(bytes.count) <= 0x10_0000,
              (address % 0x1000 == 0 && largeErase) || bytes.count % 0x100 == 0 else { throw GipCodec.Failure.length }
        let length = UInt32(bytes.count)
        let pages = bytes.count % 0x100 == 0

        var offset: UInt32 = 0
        while offset < length {
            let target = address + offset
            let left = length - offset
            // Whole sectors only, unless the region itself is page-aligned.
            let large = [GipRequest.EraseUnit.block, .sector].first { largeErase && target % $0.size == 0 && left >= $0.size }
            let unit = large ?? (pages ? GipRequest.EraseUnit.page : .sector)
            try session.change(.erase(address: target, unit: unit), permit: permit)
            if offset == 0 { try check(.firstErase) }
            offset += unit.size
            progress(Double(min(offset, length)) / Double(length) / 2)
        }
        let blank = GipCodec.crc16(repeatElement(0xFF, count: bytes.count))
        guard try session.checksum(address: address, length: length) == blank else {
            throw GipSession.Failure.checksum(address: address)
        }

        try check(.erased)

        for start in Array(stride(from: 256, to: bytes.count, by: 256)) + [0] {
            defer { if start > 0 { progress(0.5 + Double(start) / Double(bytes.count) / 2) } }
            if start == 0 { try check(.allButFirstPage) }
            let chunk = Array(bytes[start..<min(start + 256, bytes.count)])
            try session.change(.program(address: address + UInt32(start), bytes: chunk), permit: permit)
        }
        guard try session.checksum(address: address, length: length) == GipCodec.crc16(bytes) else {
            throw GipSession.Failure.checksum(address: address)
        }
    }
}
