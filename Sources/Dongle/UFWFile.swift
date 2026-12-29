import CryptoKit
import Foundation

/// Sections of a vendor UFW file. Every checksum is verified before use.
struct UFWFile {
    enum Failure: Error, Equatable { case header, entry, section }
    private var sections: [UInt16: [UInt8]] = [:]

    init(_ bytes: [UInt8]) throws {
        guard bytes.count >= 64 else { throw Failure.header }
        let header = GipCodec.scramble(Array(bytes[..<64]), key: 0xFFFF)
        guard GipCodec.crc16(header[2...]) == GipCodec.u16(header, 0), GipCodec.u32(header, 4) == UInt32(bytes.count) else { throw Failure.header }
        let count = Int(GipCodec.u16(header, 8))
        guard (1...64).contains(count), 64 + count * 80 <= bytes.count else { throw Failure.header }
        for index in 0..<count {
            let entry = GipCodec.scramble(Array(bytes[(64 + index * 80)..<(144 + index * 80)]), key: 0xFFFF)
            let offset = Int(GipCodec.u32(entry, 8)), size = Int(GipCodec.u32(entry, 12))
            guard offset + size <= bytes.count else { throw Failure.entry }
            let kind = GipCodec.u16(entry, 0)
            guard [0x00, 0x20, 0x21, 0x22].contains(kind), size > 0, sections[kind] == nil else { continue }
            let data = Array(bytes[offset..<offset + size])
            guard FlashCRC.of(data[...]) == GipCodec.u16(entry, 4) else { throw Failure.entry }
            sections[kind] = data
        }
    }

    /// Flash image for the page-aligned layout with the mirrored loader, as found on the controller.
    /// The receiver reported the same layout.
    func pageAligned() throws -> [UInt8] { try section(0x22) }

    func section(_ kind: UInt16) throws -> [UInt8] {
        guard let data = sections[kind] else { throw Failure.section }
        return data
    }
}

/// CRC-16/XMODEM with a table: whole program areas are checked many times.
enum FlashCRC {
    private static let table: [UInt16] = (0..<256).map { value in
        (0..<8).reduce(UInt16(value) << 8) { crc, _ in crc & 0x8000 != 0 ? (crc << 1) ^ 0x1021 : crc << 1 }
    }
    static func of(_ bytes: ArraySlice<UInt8>) -> UInt16 {
        table.withUnsafeBufferPointer { table in
            bytes.withUnsafeBufferPointer { $0.reduce(0) { ($0 << 8) ^ table[Int(UInt8(truncatingIfNeeded: $0 >> 8) ^ $1)] } }
        }
    }
}
