import Foundation

/// A receiver with 512 KB flash that starts the first complete program it finds.
final class FakeReceiver: SimulatedGipLink {
    struct Unplugged: Error {}
    var flash: [UInt8]
    var ops: [String] = []
    var changes = 0, cutAt: Int?, torn = 0
    var mode: UInt8?, location: UInt8 = 1
    /// This change stores one wrong bit.
    var faultAt: Int?
    /// Erases this much around the requested address.
    var eraseSize: Int?
    /// Unplugs after this many requests.
    var requestLimit = Int.max
    /// The process sleeps this long after every packet, while the answer is already there.
    var stall: useconds_t = 0
    private var dead = false, key = GipCodec.sdkKey
    /// The version request was answered. A checksum before it drops the connection, as seen on 5.2.1.
    private var asked = false
    private var parts: [[UInt8]] = [], queue: [[UInt8]] = []

    init(_ flash: [UInt8]) { self.flash = flash }

    /// A new connection to the same memory. Without `mode` set, the first complete program starts.
    func replug() { relink(); if let old = mode { mode = old == 1 ? 2 : 1 } }
    /// A new session without unplugging.
    func relink() { key = GipCodec.sdkKey; queue = []; parts = []; asked = false }

    static func complete(_ flash: [UInt8], _ area: ReceiverFlash.Area) -> Bool {
        let start = area.rawValue, header = GipCodec.scramble(Array(flash[start..<start + 32]), key: 0xFFFF)
        guard GipCodec.crc16(header[2...]) == GipCodec.u16(header, 0) else { return false }
        let length = Int(GipCodec.u32(header, 8))
        return length > 0x10000 && length < ReceiverFlash.areaLength
            && UInt32(FlashCRC.of(flash[(start + 32)..<(start + 32 + length)])) == GipCodec.u32(header, 4)
    }

    func receive(timeout: TimeInterval) throws -> [UInt8]? { queue.isEmpty ? nil : queue.removeFirst() }
    func send(_ packet: [UInt8]) throws {
        if dead { throw Unplugged() }
        defer { if stall > 0 { usleep(stall) } }
        let frame = Array(packet[8...])
        push([0x4C, 10, frame[2]] + Array(repeating: 0, count: 53))
        parts.append(Array(frame[4..<4 + Int(frame[3])]))
        guard frame[2] == 10 else { return }
        let request = try GipCodec.open(parts.flatMap { $0 }, key: key)
        parts = []
        requestLimit -= 1
        if requestLimit < 0 { dead = true; throw Unplugged() }
        try handle(request)
        if dead { throw Unplugged() }
    }
    private func push(_ frame: [UInt8]) { queue.append([0x10, 0, 1, 60, 0xF1, 0, 0, 0] + frame) }
    private func reply(_ payload: [UInt8], to request: GipCodec.Packet) throws {
        try GipCodec.frames(GipCodec.seal(.init(stamp: request.stamp, payload: payload), key: key)).forEach(push)
    }
    private func change(_ count: Int, _ parts: [Int], _ apply: (Int) -> Void) {
        changes += 1
        dead = changes == cutAt
        for index in 0..<(dead ? min(count, parts[torn]) : count) { apply(index) }
    }

    private func handle(_ request: GipCodec.Packet) throws {
        let p = request.payload, a = Int(GipCodec.u32(p, 4)), ok = GipCodec.le(UInt32(0))
        switch p[0] {
        case 0xC0:
            let nonce = [UInt8](repeating: 7, count: 16)
            try reply(GipCodec.le(UInt32(1)) + ok + GipCodec.le(GipCodec.toolID) + nonce, to: request)
            key = GipCodec.crc16(p[8..<24]) ^ GipCodec.crc16(nonce)
        case 0xC1:
            asked = true
            let running: UInt8 = mode ?? (Self.complete(flash, .first) ? 1 : 2)
            // The identity comes from the running loader, whichever copy is complete.
            let base = (try? GipIdentity(header: Array(flash[0x1000..<0x1020]))) == nil ? 0x10000 : 0x1000
            try reply(GipCodec.le(UInt32(2)) + ok + Array(flash[base..<base + 256]) + [0, 0, running, location], to: request)
        case 0xC2: try reply(GipCodec.le(UInt32(3)) + ok + [0, 0, 0, 0], to: request)
        case 0xC3:
            let size = [1: 0x100, 2: 0x1000, 3: 0x10000][Int(p[8])]!
            ops.append("erase \(a) \(size)")
            precondition(a + size <= 0x7D000, "settings erased")
            let real = eraseSize ?? size, base = a / real * real
            change(real, [0, real / 3, real]) { flash[base + $0] = 0xFF }
        case 0xC4:
            let data = Array(p[16..<16 + Int(GipCodec.u32(p, 12))])
            precondition(GipCodec.crc16(data) == GipCodec.u16(p, 10) && a + data.count <= 0x7D000)
            ops.append("write \(a) \(data.count)")
            change(data.count, [0, 13, 256]) { flash[a + $0] &= data[$0] }
            if changes == faultAt { flash[a + data.count / 2] ^= 1 }
        case 0xC5:
            guard asked else { dead = true; return }
            let length = Int(GipCodec.u32(p, 8))
            try reply(GipCodec.le(UInt32(5)) + ok + GipCodec.le(FlashCRC.of(flash[a..<a + length])) + [0, 0], to: request)
        case 0xCA: ops.append("RESET"); key = GipCodec.sdkKey
        case 0xCB: ops.append("allow \(a) \(GipCodec.u32(p, 8))")
        default: fatalError("opcode \(p[0])")
        }
    }
}
