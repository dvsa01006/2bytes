import Foundation

/// One SCSI command over USB Bulk-Only Transport.
protocol BootLink: AnyObject {
    /// Sends `output` or reads up to `input` bytes. Throws unless the command status is good.
    func transfer(_ command: [UInt8], output: [UInt8], input: Int) throws -> [UInt8]
    /// Brings a broken exchange back in step.
    func recover() throws
}

/// The JieLi BR23 boot mode (USB 4C4A:2342, "BR23 UBOOT1.00").
///
/// Flash access needs a small reader program in RAM. It disappears when the controller restarts.
/// There is no whole-chip erase or key-write request here on purpose.
final class BootSession {
    enum Failure: LocalizedError, Equatable {
        case notBootMode, reader, reply, flash(UInt32), range, order
        var errorDescription: String? {
            switch self {
            case .notBootMode: return t("Это не режим прошивки BR23. Другие команды не отправлялись.", "This is not the BR23 boot mode. No other command was sent.")
            case .reader: return t("Файл br23loader.bin не совпал с проверенным.", "br23loader.bin does not match the verified file.")
            case .reply: return t("Геймпад прислал неожиданный ответ.", "The controller sent an unexpected answer.")
            case .flash(let id): return String(format: t("Неизвестная память %06X.", "Unknown flash %06X."), id)
            case .range, .order: return t("Команда вне разрешённых границ остановлена.", "A command outside the allowed limits was stopped.")
            }
        }
    }

    /// Names the only addresses that may change.
    struct Permit { fileprivate let range: Range<Int> }

    static let readerSize = 11_264
    static let readerHash = "7384429e33ee1f340fbffe46aa928a0099c163e1374a40f6f9f27468a6f16ddf"
    private static let readerAddress: UInt32 = 0x12000

    private enum State { case new, identified, ready }
    private let link: any BootLink
    private let readerHash: String
    private var state = State.new

    init(link: any BootLink, readerHash: String = BootSession.readerHash) { self.link = link; self.readerHash = readerHash }

    /// Standard INQUIRY. Nothing else is sent until the name matches.
    func identify() throws {
        let reply = try link.transfer([0x12, 0, 0, 0, 36, 0], output: [], input: 36)
        func text(_ range: Range<Int>) -> String { String(decoding: reply[range], as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: " \0")) }
        guard reply.count == 36, text(8..<16) == "BR23", text(16..<32) == "UBOOT1.00" else { throw Failure.notBootMode }
        state = .identified
    }

    func start(reader: [UInt8]) throws {
        guard state == .identified else { throw Failure.order }
        guard reader.count == Self.readerSize, Codec.sha256(reader) == readerHash else { throw Failure.reader }
        for offset in stride(from: 0, to: reader.count, by: 512) {
            let block = Array(reader[offset..<offset + 512])
            _ = try link.transfer(Self.command(0xFB06, Codec.be(Self.readerAddress + UInt32(offset)) + Codec.be(UInt16(512)) + [0] + Codec.le(Codec.crc16(block))),
                                  output: block, input: 0)
        }
        _ = try control(0xFB08, Codec.be(Self.readerAddress) + [0, 1])
        let info = try control(0xFC0A), id = Codec.u32(info, 2)
        // SPI NOR only. The low byte is log2 of the size.
        guard info[0] == 0x03 || info[0] == 0x16, id & 0xFF == 0x14 else { throw Failure.flash(id) }
        state = .ready
    }

    func read(at address: Int) throws -> [UInt8] {
        guard state == .ready else { throw Failure.order }
        guard address >= 0, address % Flash.page == 0, address + Flash.page <= Flash.size else { throw Failure.range }
        let bytes = try link.transfer(Self.command(0xFD05, Codec.be(UInt32(address)) + Codec.be(UInt16(Flash.page))), output: [], input: Flash.page)
        guard bytes.count == Flash.page else { throw Failure.reply }
        return bytes
    }

    func readAll(progress: (Double) -> Void = { _ in }) throws -> [UInt8] {
        var image: [UInt8] = []
        image.reserveCapacity(Flash.size)
        while image.count < Flash.size {
            image += try read(at: image.count)
            if image.count % 0x10000 == 0 { progress(Double(image.count) / Double(Flash.size)) }
        }
        return image
    }

    func recover() throws {
        guard state == .ready else { throw Failure.order }
        try link.recover()
    }

    func permit(for area: Flash.Area) -> Permit { Permit(range: area.sectors) }

    func erase(_ address: Int, permit: Permit) throws {
        try allow(address, Flash.sector, permit)
        _ = try control(0xFB01, Codec.be(UInt32(address)))
    }

    func program(_ address: Int, _ bytes: [UInt8], permit: Permit) throws {
        guard bytes.count == Flash.page else { throw Failure.range }
        try allow(address, Flash.page, permit)
        _ = try link.transfer(Self.command(0xFB04, Codec.be(UInt32(address)) + Codec.be(UInt16(bytes.count)) + [0] + Codec.le(Codec.crc16(bytes))), output: bytes, input: 0)
    }

    private func allow(_ address: Int, _ length: Int, _ permit: Permit) throws {
        guard state == .ready else { throw Failure.order }
        guard address % length == 0, permit.range.contains(address), address + length <= permit.range.upperBound else { throw Failure.range }
    }

    private func control(_ opcode: UInt16, _ arguments: [UInt8] = []) throws -> [UInt8] {
        let reply = try link.transfer(Self.command(opcode, arguments), output: [], input: 16)
        guard reply.count == 16, Array(reply[..<2]) == Codec.be(opcode) else { throw Failure.reply }
        return Array(reply[2...])
    }

    private static func command(_ opcode: UInt16, _ arguments: [UInt8]) -> [UInt8] {
        let bytes = Codec.be(opcode) + arguments
        return bytes + Array(repeating: 0xFF, count: 16 - bytes.count)
    }
}
