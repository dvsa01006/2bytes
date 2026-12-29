import CryptoKit
import Foundation

/// One receiver firmware, split the way it lies in memory.
struct ReceiverImage {
    let identity: GipIdentity
    /// From 0x0: a blank sector, then the loader with the addresses of both program areas. Never written.
    let mainLoader: [UInt8]
    /// The vendor puts this at 0x10000 while it replaces the main loader. Never written here.
    let spareLoader: [UInt8]
    let program: [UInt8]

    init(_ file: UFWFile) throws {
        typealias Map = ReceiverFlash
        let main = try file.pageAligned(), base = try file.section(0x00)
        guard main.count > Map.loaderLength, base.count > Map.loaderLength, main.count % 0x100 == 0,
              main.count - Map.loaderLength <= Map.areaLength,
              let identity = try? GipIdentity(header: Array(main[..<32])), Map.supports(identity) else { throw UFWFile.Failure.section }
        self.identity = identity
        mainLoader = Array(repeating: 0xFF, count: Map.loaderBase) + main[..<Map.loaderLength]
        program = Array(main[Map.loaderLength...])
        // The same two directory entries as in the vendor library: offsets count from 0x10000.
        var spare = Array(base[..<Map.loaderLength])
        Self.relocate(&spare, entry: 0x60, mark: 0x0FFF, to: Map.Area.first)
        Self.relocate(&spare, entry: 0x80, mark: 0xFFFF, to: Map.Area.second)
        spareLoader = spare
    }

    /// Known receiver files. None is part of the app: the owner adds one. Any other file is refused.
    enum Bundled: String, CaseIterable {
        case wuchang = "00", xbox360 = "61", factory = "G7Pro-dongle-1.52"

        private var sha256: String {
            switch self {
            case .wuchang: return "46c9b86f5de8c3674632a7d397fb0f9528078ba4ef0bd6b6baced46e1e27b1a1"
            case .xbox360: return "6c4fbb96c76179e9ae9b7d57b9a0dbacb2161465fe23871cab6171ddf736e125"
            case .factory: return "61d11a780f2c35d7eb83fec0faf5fcf36d18d31a7f63cc54c57d0023610a9ffb"
            }
        }

        func matches(_ data: Data) -> Bool { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == sha256 }

        func image(in folder: URL) throws -> ReceiverImage {
            let data = try Data(contentsOf: folder.appendingPathComponent("\(rawValue).ufw"))
            guard matches(data) else { throw UFWFile.Failure.section }
            return try ReceiverImage(UFWFile(Array(data)))
        }
    }

    /// The firmware a receiver was running when its full copy was made.
    init(copy flash: [UInt8]) throws {
        typealias Map = ReceiverFlash
        guard flash.count == ReceiverFlash.size else { throw UFWFile.Failure.section }
        let complete = [Map.Area.first, .second].compactMap { area in Self.program(in: flash, area: area) }
        let main = Array(flash[..<(Map.loaderBase + Map.loaderLength)])
        guard complete.count == 1, main[..<Map.loaderBase].allSatisfy({ $0 == 0xFF }),
              let identity = try? GipIdentity(header: Array(main[Map.loaderBase..<Map.loaderBase + 32])), Map.supports(identity) else {
            throw UFWFile.Failure.section
        }
        self.identity = identity
        mainLoader = main
        program = complete[0]
        var spare = Array(main[Map.loaderBase...])
        Self.relocate(&spare, entry: 0x60, mark: 0x0FFF, to: Map.Area.first)
        Self.relocate(&spare, entry: 0x80, mark: 0xFFFF, to: Map.Area.second)
        spareLoader = spare
    }

    /// Whole pages of a program whose header and data checksums are both correct.
    private static func program(in flash: [UInt8], area: ReceiverFlash.Area) -> [UInt8]? {
        let start = area.rawValue, header = GipCodec.scramble(Array(flash[start..<start + 32]), key: 0xFFFF)
        guard GipCodec.crc16(header[2...]) == GipCodec.u16(header, 0) else { return nil }
        let length = Int(GipCodec.u32(header, 8)), pages = (32 + length + 0xFF) / 0x100 * 0x100
        guard length > 0, pages <= ReceiverFlash.areaLength,
              UInt32(FlashCRC.of(flash[(start + 32)..<(start + 32 + length)])) == GipCodec.u32(header, 4) else { return nil }
        guard flash[(start + 32 + length)..<(start + pages)].allSatisfy({ $0 == 0xFF }) else { return nil }
        return Array(flash[start..<start + pages])
    }

    private static func relocate(_ bytes: inout [UInt8], entry: Int, mark: UInt16, to area: ReceiverFlash.Area) {
        var plain = GipCodec.scramble(Array(bytes[entry..<entry + 32]), key: 0xFFFF)
        let offset = UInt32(area.rawValue) &- UInt32(ReceiverFlash.spareBase)
        plain.replaceSubrange(2..<12, with: GipCodec.le(mark) + GipCodec.le(offset &+ 32) + GipCodec.le(offset))
        plain.replaceSubrange(0..<2, with: GipCodec.le(GipCodec.crc16(plain[2...])))
        bytes.replaceSubrange(entry..<entry + 32, with: GipCodec.scramble(plain, key: 0xFFFF))
    }
}

/// Memory map of the G7 Pro receiver for update layout 1 with 256-byte erase.
enum ReceiverFlash {
    static let firmwareKey: UInt16 = 0x4317
    static let loaderBase = 0x1000, loaderLength = 0x1B00
    static let spareBase = 0x10000
    static let areaLength = 0x3DA00
    static let size = 0x80000, settings = 0x7D000
    /// Both program areas. The loader lies below and the settings above.
    static let programs: Range<UInt32> = 0x2B00..<0x7DF00

    enum Area: Int {
        case first = 0x2B00, second = 0x40500
        var other: Area { self == .first ? .second : .first }
    }

    static func supports(_ identity: GipIdentity) -> Bool {
        (identity.product == "JS_3103_U_DG" && identity.version.hasPrefix("5."))
            || (identity.product == "JS_3103_DG" && identity.version.hasPrefix("1."))
    }
}

/// Recognises the receiver and the program it runs. Only reads.
struct ReceiverUpdate {
    enum Failure: LocalizedError, Equatable {
        case product, layout, loader, unknownProgram

        var errorDescription: String? {
            switch self {
            case .product: return t("Это не приёмник обычного G7 Pro и не Wuchang.", "This is not a G7 Pro or Wuchang dongle.")
            case .layout: return t("Приёмник сообщил незнакомую разметку памяти. Запись запрещена.", "The dongle reported an unknown memory layout. Writing is refused.")
            case .loader: return t("Загрузочная часть приёмника отличается от ожидаемой. Запись запрещена.", "The dongle's loader is not the expected one. Writing is refused.")
            case .unknownProgram: return t("Прошивка донгла не совпадает ни с копией, ни с новой.", "The dongle's firmware matches neither the copy nor the new one.")
            }
        }
    }

    let image: ReceiverImage
    let session: GipSession

    /// Reads only. Returns the area the receiver runs from.
    func inspect() throws -> ReceiverFlash.Area {
        typealias Map = ReceiverFlash
        let layout = try session.identify(firmwareKey: Map.firmwareKey)
        guard Map.supports(layout.identity) else { throw Failure.product }
        guard layout.location == 1, layout.mode == 1 || layout.mode == 2 else { throw Failure.layout }
        let body = Array(image.mainLoader[(Map.loaderBase + 32)...])
        guard try session.checksum(address: UInt32(Map.loaderBase + 32), length: UInt32(body.count)) == GipCodec.crc16(body) else {
            throw Failure.loader
        }
        return layout.mode == 1 ? .first : .second
    }
}
