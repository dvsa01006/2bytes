import CryptoKit
import Foundation

/// Checksums and the XOR streams used in the controller's flash.
enum Codec {
    private static let table: [UInt16] = (0..<256).map { value in
        (0..<8).reduce(UInt16(value) << 8) { crc, _ in crc & 0x8000 != 0 ? (crc << 1) ^ 0x1021 : crc << 1 }
    }

    /// CRC-16/XMODEM.
    static func crc16(_ bytes: [UInt8]) -> UInt16 {
        table.withUnsafeBufferPointer { table in
            bytes.withUnsafeBufferPointer { $0.reduce(0) { ($0 << 8) ^ table[Int(UInt8(truncatingIfNeeded: $0 >> 8) ^ $1)] } }
        }
    }

    /// Its own inverse.
    static func scramble(_ bytes: [UInt8], key: UInt16) -> [UInt8] {
        var state = key
        return bytes.map { byte in
            defer { state = state & 0x8000 != 0 ? (state << 1) ^ 0x1021 : state << 1 }
            return byte ^ UInt8(truncatingIfNeeded: state)
        }
    }

    static func sha256(_ bytes: [UInt8]) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    static func le(_ value: some FixedWidthInteger) -> [UInt8] { withUnsafeBytes(of: value.littleEndian) { Array($0) } }
    static func be(_ value: some FixedWidthInteger) -> [UInt8] { withUnsafeBytes(of: value.bigEndian) { Array($0) } }
    static func u16(_ bytes: [UInt8], _ at: Int) -> UInt16 { UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8 }
    static func u32(_ bytes: [UInt8], _ at: Int) -> UInt32 { UInt32(u16(bytes, at)) | UInt32(u16(bytes, at + 2)) << 16 }
}

/// Memory map of the G7 Pro Wuchang controller: three loader copies, two program areas, settings.
enum Flash {
    static let size = 0x100000, sector = 0x1000, page = 0x100
    static let loaders = [0x00000, 0x01000, 0x10000]

    enum Area: CaseIterable {
        case first, second
        /// Address of the 32-byte header. The program follows it.
        var start: Int { self == .first ? 0x11000 : 0x86F00 }
        /// Whole sectors that belong to this area only.
        var sectors: Range<Int> { self == .first ? 0x11000..<0x86000 : 0x86000..<0xFC000 }
        /// First sector: the one with the header.
        var head: Int { sectors.lowerBound }
        /// Start of a 64 KB block that lies wholly inside this area.
        var probe: Int { self == .first ? 0x20000 : 0x90000 }
    }

    /// Length of a program that the loader would accept, or nil.
    static func programLength(_ flash: [UInt8], _ area: Area) -> Int? {
        let start = area.start, header = Codec.scramble(Array(flash[start..<start + 32]), key: 0xFFFF)
        guard Codec.crc16(Array(header[2...])) == Codec.u16(header, 0) else { return nil }
        let length = Int(Codec.u32(header, 8))
        guard length > 0x10000, start + 32 + length <= area.sectors.upperBound,
              UInt32(Codec.crc16(Array(flash[(start + 32)..<(start + 32 + length)]))) == Codec.u32(header, 4) else { return nil }
        return length
    }

    /// The accepted program with its header, or nil.
    static func program(_ flash: [UInt8], _ area: Area) -> [UInt8]? {
        programLength(flash, area).map { Array(flash[area.start..<area.start + 32 + $0]) }
    }
}

/// One firmware version and the bytes that change its Bluetooth mode.
///
/// 5.4.4 contains a complete Xbox mode for Bluetooth, but at every start it resets the saved mode
/// to 3, the GameSir one. With 5 in the comparison and in the replacement, the Xbox mode is always used.
/// 2.4.4 reads the saved mode and accepts 3, 5 and 6. Changed, it accepts only 5 and starts with 5 otherwise.
/// Every firmware is recognised by SHA-256, wherever it comes from.
struct Firmware {
    struct Edit { let offset: Int, old: UInt8, new: UInt8 }

    let name: String
    /// Version and product as stored in the loader header.
    let version: String, product: String
    /// SHA-256 of the loader sector without its version, name and their checksums.
    let loader: String
    /// SHA-256 of the header and program as they lie in the flash.
    let program: String
    /// Offsets from the header, in the decoded program.
    let edits: [Edit]
    /// SHA-256 of the program an ordinary G7 Pro is sold with. It has the same chip key, loader code and layout.
    var retail = ""

    static let wuchang544 = Firmware(
        name: "5.4.4", version: "5.44", product: "JS_3103_U_DV",
        loader: "116b07ce9636e70040e26e3e47e03a78d7f3ee6036f1f01d2ffe18377131d26c",
        program: "e8f5ffd761e060ef5e2187f44b70bee82c940d7fba6bacff04492d3e3ae55753",
        edits: [Edit(offset: 0xD42B, old: 0x06, new: 0x0A), Edit(offset: 0xD441, old: 0x23, new: 0x25)],
        retail: "fbae7a7a5b0f3a7d4cc40500616626b293c413e491da572b2330dd436315b46a")

    /// The ordinary G7 Pro. The offsets were found by reading its code, see README.
    static let retail244 = Firmware(
        name: "2.4.4", version: "2.44", product: "JS_3103_DV", loader: wuchang544.loader, program: wuchang544.retail,
        edits: [Edit(offset: 0xC217, old: 0x23, new: 0x25), Edit(offset: 0xC25E, old: 0x59, new: 0x49),
                Edit(offset: 0xC25F, old: 0x28, new: 0x20), Edit(offset: 0xC271, old: 0x23, new: 0x25)])

    /// The program 5.4.4 as it lies in the flash: header and code, nothing of a single controller.
    enum Wuchang {
        static let name = "G7ProW-5.44.bin"
        static func matches(_ data: Data) -> Bool { data.count < Flash.size && Codec.sha256(Array(data)) == wuchang544.program }
    }

    /// The vendor's own file with controller firmware 2.4.4. Any other file is refused.
    enum Retail {
        static let name = "G7Pro-2.44.ufw"
        static func matches(_ data: Data) -> Bool { Codec.sha256(Array(data)) == "b3a6c4f828d938c6246507e97b029926c5484d4d9e4111f1915982ed505aa358" }
        /// The header and program as they lie in the flash.
        static func program(_ data: Data) -> [UInt8]? {
            guard matches(data), let image = try? UFWFile(Array(data)).pageAligned(), image.count > Flash.sector + 32 else { return nil }
            let length = Int(Codec.u32(Codec.scramble(Array(image[Flash.sector..<Flash.sector + 32]), key: 0xFFFF), 8))
            guard Flash.sector + 32 + length <= image.count else { return nil }
            let program = Array(image[Flash.sector..<Flash.sector + 32 + length])
            return Codec.sha256(program) == wuchang544.retail ? program : nil
        }
    }

    static func maskedLoader(_ flash: [UInt8], at base: Int) -> String {
        var bytes = Array(flash[base..<base + Flash.sector])
        for index in [0, 1, 4, 5, 6, 7] + Array(16..<32) { bytes[index] = 0 }
        return Codec.sha256(bytes)
    }

    /// The same hardware and loader code with another version of this family: Wuchang 5.x or the ordinary 2.x.
    /// The copies after the first one may be blank. They are never written.
    func acceptsLoader(_ flash: [UInt8]) -> Bool {
        func good(_ base: Int) -> Bool {
            let header = Array(flash[base..<base + 32]), plain = Codec.scramble(header, key: 0xFFFF)
            let text = { (range: Range<Int>) in String(decoding: header[range].prefix { $0 != 0 && $0 != 0xFF }, as: UTF8.self) }
            let found = (text(16..<32), text(4..<8))
            return Codec.crc16(Array(plain[2...])) == Codec.u16(plain, 0) && Self.maskedLoader(flash, at: base) == loader
                && (found == (product, version) || found.0 == "JS_3103_U_DV" && found.1.hasPrefix("5.") || found.0 == "JS_3103_DV" && found.1.hasPrefix("2."))
        }
        return good(0) && Flash.loaders.dropFirst().allSatisfy { base in good(base) || flash[base..<base + Flash.sector].allSatisfy { $0 == 0xFF } }
    }
    /// The controller was made as an ordinary one.
    static func madeOrdinary(_ flash: [UInt8]) -> Bool { Array(flash[16..<26]) == Array("JS_3103_DV".utf8) }

    /// The stock program with the edits and new checksums, or nil for any other firmware.
    func edited(_ stock: [UInt8]) -> [UInt8]? {
        Codec.sha256(stock) == program ? Self.applying(edits, to: stock) : nil
    }

    /// The stock program from an edited one, or nil for any other firmware.
    func restored(_ edited: [UInt8]) -> [UInt8]? {
        let back = edits.map { Edit(offset: $0.offset, old: $0.new, new: $0.old) }
        return Self.applying(back, to: edited).flatMap { Codec.sha256($0) == program ? $0 : nil }
    }

    private static func applying(_ edits: [Edit], to source: [UInt8]) -> [UInt8]? {
        guard source.count > 32 else { return nil }
        var plain = decoded(source), result = source
        var header = Codec.scramble(Array(source[..<32]), key: 0xFFFF)
        guard Codec.u16(header, 2) == Codec.crc16(Array(plain[32...])),
              edits.allSatisfy({ (32..<source.count).contains($0.offset) && plain[$0.offset] == $0.old }) else { return nil }
        for edit in edits {
            // The flash cipher is an XOR stream that depends on the position only.
            result[edit.offset] ^= edit.old ^ edit.new
            plain[edit.offset] = edit.new
        }
        guard decoded(result)[32...] == plain[32...] else { return nil }
        header.replaceSubrange(2..<4, with: Codec.le(Codec.crc16(Array(plain[32...]))))
        header.replaceSubrange(4..<8, with: Codec.le(UInt32(Codec.crc16(Array(result[32...])))))
        header.replaceSubrange(0..<2, with: Codec.le(Codec.crc16(Array(header[2...]))))
        result.replaceSubrange(0..<32, with: Codec.scramble(header, key: 0xFFFF))
        return result
    }

    static func decoded(_ area: [UInt8]) -> [UInt8] {
        stride(from: 0, to: area.count, by: 32).flatMap { start in
            Codec.scramble(Array(area[start..<min(start + 32, area.count)]), key: 0x4317 ^ UInt16(truncatingIfNeeded: (start - 32) >> 2))
        }
    }
}
