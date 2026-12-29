import Foundation

/// Wire format of the vendor GIP update channel.
///
/// Recovered from `JL_Upgrade_Gip.dll` (packets, frames) and from its caller in
/// GameSir Nexus (envelope, SDK key, tool ID), then checked by executing the DLL
/// against a synthetic device. Confirmed on a Wuchang receiver with 5.2.1, 5.1.9 and 6.19.
enum GipCodec {
    static let blockSize = 512
    static let frameSize = 56
    static let framesPerBlock = 10
    static let sdkKey: UInt16 = 0x5A5A
    static let toolID: UInt32 = 0x55AA_55AA

    enum Failure: Error, Equatable {
        case length
        case magic
        case headerChecksum
        case version
        case payloadChecksum
        case frame
    }

    /// CRC-16/XMODEM.
    static func crc16(_ bytes: some Sequence<UInt8>, seed: UInt16 = 0) -> UInt16 {
        var crc = seed
        for byte in bytes {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 { crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x1021 : crc << 1 }
        }
        return crc
    }

    /// Self-inverse keystream. The state restarts for each 512-byte block.
    static func scramble(_ bytes: [UInt8], key: UInt16) -> [UInt8] {
        var state = key
        return bytes.enumerated().map { index, byte in
            if index % blockSize == 0 { state = key }
            defer { state = state & 0x8000 != 0 ? (state << 1) ^ 0x1021 : state << 1 }
            return byte ^ UInt8(truncatingIfNeeded: state)
        }
    }

    struct Packet: Equatable {
        var stamp: UInt32
        var payload: [UInt8]
    }

    static func seal(_ packet: Packet, key: UInt16) throws -> [UInt8] {
        guard packet.payload.count <= blockSize - 16 else { throw Failure.length }
        let head = le(UInt16(1)) + le(crc16(packet.payload)) + le(UInt16(packet.payload.count)) + le(packet.stamp)
        var block = Array("JSUD".utf8) + le(crc16(head)) + head + packet.payload
        block += Array(repeating: 0, count: blockSize - block.count)
        return scramble(block, key: key)
    }

    static func open(_ block: [UInt8], key: UInt16) throws -> Packet {
        guard block.count == blockSize else { throw Failure.length }
        let plain = scramble(block, key: key)
        guard plain.starts(with: Array("JSUD".utf8)) else { throw Failure.magic }
        guard crc16(plain[6..<16]) == u16(plain, 4) else { throw Failure.headerChecksum }
        guard u16(plain, 6) == 1 else { throw Failure.version }
        let length = Int(u16(plain, 10))
        guard length <= blockSize - 16 else { throw Failure.length }
        let payload = Array(plain[16..<16 + length])
        guard crc16(payload) == u16(plain, 8) else { throw Failure.payloadChecksum }
        return Packet(stamp: u32(plain, 12), payload: payload)
    }

    /// Splits a block into ten frames: `4A 0A index length data…`.
    static func frames(_ block: [UInt8]) throws -> [[UInt8]] {
        guard block.count == blockSize else { throw Failure.length }
        return (0..<framesPerBlock).map { index in
            let part = block[(index * 52)..<min((index + 1) * 52, blockSize)]
            let frame = [0x4A, UInt8(framesPerBlock), UInt8(index + 1), UInt8(part.count)] + part
            return frame + Array(repeating: 0, count: frameSize - frame.count)
        }
    }

    enum Inbound: Equatable {
        case acknowledged(index: UInt8)
        case data(index: UInt8, bytes: [UInt8])
    }

    static func parse(frame: [UInt8]) throws -> Inbound {
        guard frame.count == frameSize, frame[1] == UInt8(framesPerBlock),
              (1...UInt8(framesPerBlock)).contains(frame[2]) else { throw Failure.frame }
        switch frame[0] {
        case 0x4C: return .acknowledged(index: frame[2])
        case 0x4A:
            let expected = frame[2] == UInt8(framesPerBlock) ? blockSize - 9 * 52 : 52
            guard Int(frame[3]) == expected else { throw Failure.frame }
            return .data(index: frame[2], bytes: Array(frame[4..<4 + expected]))
        default: throw Failure.frame
        }
    }

    /// Host to device: GIP command `0F`, 60-byte payload `F0 00 00 00` + frame.
    static func envelope(_ frame: [UInt8], sequence: UInt8) throws -> [UInt8] {
        guard frame.count == frameSize, sequence != 0 else { throw Failure.frame }
        return [0x0F, 0x00, sequence, 60, 0xF0, 0, 0, 0] + frame
    }

    /// Device to host: `10`, 60-byte payload starting with `F1`. Other GIP traffic
    /// (input, announcements, configuration replies) yields nil. Seen on receiver 5.2.1.
    static func unwrap(_ usb: [UInt8]) -> [UInt8]? {
        guard usb.count >= 64, usb[0] == 0x10, usb[3] == 60, usb[4] == 0xF1 else { return nil }
        return Array(usb[8..<64])
    }

    static func le(_ value: some FixedWidthInteger) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian) { Array($0) }
    }
    static func u16(_ bytes: [UInt8], _ at: Int) -> UInt16 { UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8 }
    static func u32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        UInt32(u16(bytes, at)) | UInt32(u16(bytes, at + 2)) << 16
    }
}

/// Requests of the update channel. `isReadOnly` describes the documented purpose;
/// its effect on real hardware has not been measured.
enum GipRequest: Equatable {
    case handshake(nonce: [UInt8])
    case identify(firmwareKey: UInt16)
    case result
    case erase(address: UInt32, unit: EraseUnit)
    case program(address: UInt32, bytes: [UInt8])
    case checksum(address: UInt32, length: UInt32)
    case reset
    case allowRange(start: UInt32, end: UInt32)

    enum EraseUnit: UInt8, CaseIterable {
        case page = 1, sector = 2, block = 3
        var size: UInt32 { [.page: 0x100, .sector: 0x1000, .block: 0x10000][self]! }
    }

    var isReadOnly: Bool {
        switch self {
        case .handshake, .identify, .result, .checksum: return true
        case .erase, .program, .reset, .allowRange: return false
        }
    }

    var expectsReply: Bool { isReadOnly }

    /// For the journal: never the bytes to write or the handshake numbers.
    var summary: String {
        func hex(_ value: UInt32) -> String { String(format: "0x%05X", value) }
        switch self {
        case .handshake: return "handshake"
        case .identify: return "version"
        case .result: return "result"
        case .erase(let address, let unit): return "erase \(hex(address)) \(unit.size)"
        case .program(let address, let bytes): return "write \(hex(address)) \(bytes.count) crc " + String(format: "%04X", GipCodec.crc16(bytes))
        case .checksum(let address, let length): return "checksum \(hex(address)) \(length)"
        case .reset: return "reset"
        case .allowRange(let start, let end): return "allow \(hex(start)) \(hex(end))"
        }
    }

    func payload() throws -> [UInt8] {
        func body(_ opcode: UInt8, _ fields: [UInt8], size: Int = 24) -> [UInt8] {
            let bytes = [opcode, 0, 0, 0] + fields
            return bytes + Array(repeating: 0, count: size - bytes.count)
        }
        switch self {
        case .handshake(let nonce):
            guard nonce.count == 16 else { throw GipCodec.Failure.length }
            return body(0xC0, GipCodec.le(GipCodec.toolID) + nonce)
        case .identify(let key): return body(0xC1, GipCodec.le(key))
        case .result: return body(0xC2, [])
        case .erase(let address, let unit):
            guard address % unit.size == 0 else { throw GipCodec.Failure.length }
            return body(0xC3, GipCodec.le(address) + [unit.rawValue])
        case .program(let address, let bytes):
            guard (1...256).contains(bytes.count) else { throw GipCodec.Failure.length }
            return body(0xC4, GipCodec.le(address) + [0, 0] + GipCodec.le(GipCodec.crc16(bytes))
                + GipCodec.le(UInt32(bytes.count)), size: 16) + bytes
                + Array(repeating: 0, count: 8)
        case .checksum(let address, let length):
            return body(0xC5, GipCodec.le(address) + GipCodec.le(length))
        case .reset: return body(0xCA, [])
        case .allowRange(let start, let end):
            return body(0xCB, GipCodec.le(start) + GipCodec.le(end))
        }
    }
}

/// Firmware version and product name from the 32-byte flash header.
struct GipIdentity: Equatable {
    let version: String
    let product: String

    init(header: [UInt8]) throws {
        guard header.count == 32 else { throw GipCodec.Failure.length }
        let plain = GipCodec.scramble(header, key: 0xFFFF)
        guard GipCodec.crc16(plain[2...]) == GipCodec.u16(plain, 0) else {
            throw GipCodec.Failure.headerChecksum
        }
        func text(_ bytes: ArraySlice<UInt8>) throws -> String {
            let trimmed = bytes.prefix { $0 != 0 && $0 != 0xFF }
            guard !trimmed.isEmpty, trimmed.allSatisfy({ (0x21...0x7E).contains($0) }) else {
                throw GipCodec.Failure.frame
            }
            return String(decoding: trimmed, as: UTF8.self)
        }
        // Version and name travel in the clear; the other fields are scrambled.
        version = try text(header[4..<8])
        product = try text(header[16..<32])
    }
}
