import Foundation
import IOKit
import IOUSBHost

/// Bulk-Only Transport to 4C4A:2342. macOS attaches its own disk driver to this device,
/// so opening it needs device capture, which the system allows only to root.
final class USBBootLink: BootLink {
    enum Failure: LocalizedError {
        case count(Int)
        case administrator
        case interface
        case access
        case usb(String)
        case status(UInt8)
        case protocolError

        var errorDescription: String? {
            switch self {
            case .count(0): return t("Геймпад вышел из режима прошивки. Начните снова.", "The controller left its boot mode. Start again.")
            case .count(let count): return t("Нужно ровно одно устройство в режиме прошивки, найдено: \(count).", "Exactly one device in boot mode is needed, found: \(count).")
            case .administrator: return t("Нужны права администратора.", "Administrator rights are needed.")
            case .interface: return t("Режим прошивки не ответил.", "The boot mode did not answer.")
            case .access: return t("macOS не дала доступ к съёмным дискам. Разрешите его: Системные настройки, «Конфиденциальность и безопасность», «Файлы и папки», 2bytes.", "macOS refused access to removable volumes. Allow it in System Settings, Privacy & Security, Files & Folders, 2bytes.")
            case .usb(let message): return t("Ошибка USB: ", "USB error: ") + message
            case .status(let code): return t("Геймпад отклонил команду, код \(code).", "The controller refused a command, code \(code).")
            case .protocolError: return t("Нарушен обмен с геймпадом.", "The exchange with the controller broke.")
            }
        }
    }

    private let device: IOUSBHostDevice
    private let interface: IOUSBHostInterface
    private let input: IOUSBHostPipe
    private let output: IOUSBHostPipe
    private let trace: (String) -> Void
    private var tag: UInt32 = 0
    private var buffers: [Int: NSMutableData] = [:]
    private var broken = false
    private var started = false

    /// Registry IDs of connected boot-mode devices. Sends nothing.
    static func devices() -> [UInt64] {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary? else { return [] }
        matching["idVendor"] = 0x4C4A
        matching["idProduct"] = 0x2342
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var found: [UInt64] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var id: UInt64 = 0
            if IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS { found.append(id) }
        }
        return found
    }

    init(trace: @escaping (String) -> Void = { _ in }) throws {
        self.trace = trace
        let found = Self.devices()
        guard found.count == 1 else { throw Failure.count(found.count) }
        guard geteuid() == 0 else { throw Failure.administrator }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(found[0]))
        guard service != 0 else { throw Failure.count(0) }
        defer { IOObjectRelease(service) }
        Self.waitForDiskDriver(service)
        do {
            let device = try IOUSBHostDevice(__ioService: service, options: [.deviceCapture], queue: nil, interestHandler: nil)
            trace("device captured")
            do {
                // macOS has normally configured the device already. Doing it again may
                // reset the boot mode's own state.
                if !Self.hasInterface(service) {
                    try device.__configure(withValue: 1, matchInterfaces: false)
                    trace("configured")
                }
                let interface = try Self.openInterface(of: service, trace: trace)
                do {
                    let addresses = try Self.endpoints(of: interface)
                    input = try interface.copyPipe(withAddress: addresses.input)
                    output = try interface.copyPipe(withAddress: addresses.output)
                } catch {
                    interface.destroy()
                    throw error
                }
                self.device = device
                self.interface = interface
            } catch {
                device.destroy()
                throw error
            }
        } catch let error as Failure {
            throw error
        } catch {
            throw Failure.usb(error.localizedDescription)
        }
        maxLUN()
    }

    deinit { close() }

    private var closed = false
    func close() {
        guard !closed else { return }
        closed = true
        buffers.removeAll()
        interface.destroy()
        device.destroy()
    }

    func transfer(_ command: [UInt8], output bytes: [UInt8], input length: Int) throws -> [UInt8] {
        guard !broken, !closed, bytes.isEmpty || length == 0 else { throw Failure.protocolError }
        broken = true // Cleared only after a complete, valid exchange.
        if !started { return try first(command, input: length) }
        let (reply, raw) = try exchange(command, output: bytes, input: length)
        guard let status = try? BulkOnly.status(raw, tag: tag) else { throw Failure.protocolError }
        broken = false
        guard status.code == 0 else { throw Failure.status(status.code) }
        return reply
    }

    /// Standard recovery in the middle of a session, proven by a complete INQUIRY.
    func recover() throws {
        guard started, !closed else { throw Failure.protocolError }
        broken = true
        for attempt in 1...3 {
            resetTransport()
            do {
                let (reply, raw) = try exchange([0x12, 0, 0, 0, 36, 0], output: [], input: 36)
                if reply.count == 36, (try? BulkOnly.status(raw, tag: tag))?.code == 0 {
                    broken = false
                    return
                }
            } catch { trace("recovery \(attempt): \(error.localizedDescription)") }
        }
        throw Failure.protocolError
    }

    /// The capture interrupts the system disk driver, so the exchange may start out of step.
    /// Only the standard INQUIRY is repeated here, after the standard recovery.
    private func first(_ command: [UInt8], input length: Int) throws -> [UInt8] {
        guard command.first == 0x12 else { throw Failure.protocolError }
        for attempt in 1...3 {
            do {
                if attempt > 1 { resetTransport() }
                if attempt == 3 { _ = try exchange([0, 0, 0, 0, 0, 0], output: [], input: 0) } // TEST UNIT READY
                let (reply, raw) = try exchange(command, output: [], input: length)
                // A good status without the data is not an answer yet.
                if reply.count == length, let status = try? BulkOnly.status(raw, tag: tag), status.code == 0 {
                    started = true
                    broken = false
                    return reply
                }
            } catch { trace("attempt \(attempt): \(error.localizedDescription)") }
        }
        throw Failure.protocolError
    }

    /// One command. Returns the data and the raw status packet.
    private func exchange(_ command: [UInt8], output bytes: [UInt8], input length: Int) throws -> ([UInt8], [UInt8]) {
        tag &+= 1
        let name = command.prefix(2).map { String(format: "%02X", $0) }.joined()
        try send(BulkOnly.wrapper(command, tag: tag, output: bytes.count, input: length))
        if !bytes.isEmpty { try send(bytes) }
        let reply = length > 0 ? try receive(length) : []
        if BulkOnly.isStatus(reply), length != BulkOnly.statusSize {
            trace("\(name) status instead of data \(Self.hex(reply))")
            return ([], reply)
        }
        let raw = try receive(BulkOnly.statusSize)
        let valid = (try? BulkOnly.status(raw, tag: tag))?.code == 0
        if name != "FD05" || !valid { trace("\(name) tag \(tag) data \(Self.hex(Array(reply.prefix(40)))) status \(Self.hex(raw))") }
        return (reply, raw)
    }

    /// Bulk-Only Mass Storage Reset and cleared stalls, as the USB standard prescribes.
    private func resetTransport() {
        control(0x21, 0xFF, length: 0, name: "BOT reset")
        for (name, pipe) in [("in", input), ("out", output)] {
            do { try pipe.clearStall() } catch { trace("clear \(name): \(error.localizedDescription)") }
        }
        maxLUN()
    }

    private func maxLUN() { control(0xA1, 0xFE, length: 1, name: "GET MAX LUN") }

    private func control(_ type: UInt8, _ code: UInt8, length: Int, name: String) {
        let number = UInt16(interface.interfaceDescriptor.pointee.bInterfaceNumber)
        let request = IOUSBDeviceRequest(bmRequestType: type, bRequest: code, wValue: 0, wIndex: number,
                                         wLength: UInt16(length))
        do {
            let buffer = length > 0 ? NSMutableData(length: length) : nil
            var count = 0
            try device.__send(request, data: buffer, bytesTransferred: &count, completionTimeout: 2)
            trace("\(name) ok \(buffer.map { Self.hex(Array(Data(referencing: $0).prefix(count))) } ?? "")")
        } catch { trace("\(name): \(error.localizedDescription)") }
    }

    private static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined() }

    private func send(_ bytes: [UInt8]) throws {
        var count = 0
        do { try output.__sendIORequest(with: NSMutableData(data: Data(bytes)), bytesTransferred: &count, completionTimeout: 5) }
        catch { throw Failure.usb(error.localizedDescription) }
        guard count == bytes.count else { throw Failure.protocolError }
    }

    /// Always asks for whole 64-byte packets, so a short packet ends the transfer, and uses
    /// a kernel-backed buffer. The filler shows whether the bytes really came from USB.
    private func receive(_ length: Int, timeout: TimeInterval = 5) throws -> [UInt8] {
        let size = (length + 63) / 64 * 64
        var count = 0
        do {
            let buffer = try buffers[size] ?? interface.ioData(withCapacity: size)
            buffers[size] = buffer
            memset(buffer.mutableBytes, 0xA5, size)
            try input.__sendIORequest(with: buffer, bytesTransferred: &count, completionTimeout: timeout)
            return Array(UnsafeRawBufferPointer(start: buffer.bytes, count: min(count, size)))
        } catch { throw Failure.usb(error.localizedDescription + " (0x" + String(UInt32(truncatingIfNeeded: (error as NSError).code), radix: 16) + ")") }
    }

    /// macOS gives the device to its disk driver a few milliseconds after it appears. The capture
    /// removes a driver that is already there, but one that comes later would keep the interface.
    private static func waitForDiskDriver(_ device: io_service_t) {
        let deadline = Date().addingTimeInterval(1)
        while Date() < deadline {
            var iterator: io_iterator_t = 0
            guard IORegistryEntryCreateIterator(device, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator) == KERN_SUCCESS else { return }
            var found = false
            while case let child = IOIteratorNext(iterator), child != 0 {
                if IOObjectConformsTo(child, "IOUSBMassStorageDriver") != 0 { found = true }
                IOObjectRelease(child)
            }
            IOObjectRelease(iterator)
            if found { return }
            usleep(2000)
        }
    }

    private static func hasInterface(_ device: io_service_t) -> Bool {
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &iterator) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(iterator) }
        var found = false
        while case let child = IOIteratorNext(iterator), child != 0 {
            if IOObjectConformsTo(child, "IOUSBHostInterface") != 0 { found = true }
            IOObjectRelease(child)
        }
        return found
    }

    private static func openInterface(of device: io_service_t, trace: (String) -> Void) throws -> IOUSBHostInterface {
        let deadline = Date().addingTimeInterval(2)
        var last: Error = Failure.interface, shown: UInt32?
        repeat {
            var iterator: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &iterator) == KERN_SUCCESS else { throw last }
            defer { IOObjectRelease(iterator) }
            while case let child = IOIteratorNext(iterator), child != 0 {
                defer { IOObjectRelease(child) }
                func number(_ key: String) -> Int? {
                    (IORegistryEntryCreateCFProperty(child, key as CFString, kCFAllocatorDefault, 0)?
                        .takeRetainedValue() as? NSNumber)?.intValue
                }
                guard number("bInterfaceClass") == 0x08, number("bInterfaceSubClass") == 0x06,
                      number("bInterfaceProtocol") == 0x50 else { continue }
                do { return try IOUSBHostInterface(__ioService: child, options: [], queue: nil, interestHandler: nil) }
                catch {
                    last = error
                    let code = UInt32(truncatingIfNeeded: (error as NSError).code)
                    if code != shown { trace("interface: 0x" + String(code, radix: 16)); shown = code }
                    // The owner has just been asked, or refused earlier: not asked again.
                    if code == 0xE00002E2 || code == 0xE00002C1 { throw Failure.access }
                }
            }
            Thread.sleep(forTimeInterval: 0.01)
        } while Date() < deadline
        throw last
    }

    private static func endpoints(of interface: IOUSBHostInterface) throws -> (input: Int, output: Int) {
        var input: Int?, output: Int?
        var current: UnsafePointer<IOUSBDescriptorHeader>?
        while let endpoint = IOUSBGetNextEndpointDescriptor(interface.configurationDescriptor, interface.interfaceDescriptor, current) {
            let address = Int(endpoint.pointee.bEndpointAddress)
            if endpoint.pointee.bmAttributes & 3 == 2 {
                if address & 0x80 != 0 { input = input ?? address } else { output = output ?? address }
            }
            current = UnsafeRawPointer(endpoint).assumingMemoryBound(to: IOUSBDescriptorHeader.self)
        }
        guard let input, let output else { throw Failure.interface }
        return (input, output)
    }
}

/// USB Mass Storage Bulk-Only Transport wrappers.
enum BulkOnly {
    enum Failure: Error, Equatable { case command, status }
    static let statusSize = 13

    static func wrapper(_ command: [UInt8], tag: UInt32, output: Int, input: Int) throws -> [UInt8] {
        guard (1...16).contains(command.count), output == 0 || input == 0 else { throw Failure.command }
        return Array("USBC".utf8) + Codec.le(tag) + Codec.le(UInt32(output + input))
            + [input > 0 ? 0x80 : 0, 0, UInt8(command.count)] + command + Array(repeating: 0, count: 16 - command.count)
    }

    struct Status: Equatable {
        let code: UInt8 // 0 passed, 1 failed, 2 phase error
        let residue: UInt32
    }

    /// The residue is reported, not enforced: callers check the exact number of bytes
    /// they received, and working BR23 tools ignore this field.
    static func status(_ bytes: [UInt8], tag: UInt32) throws -> Status {
        guard isStatus(bytes), Codec.u32(bytes, 4) == tag else { throw Failure.status }
        return Status(code: bytes[12], residue: Codec.u32(bytes, 8))
    }

    static func isStatus(_ bytes: [UInt8]) -> Bool {
        bytes.count == statusSize && bytes.starts(with: Array("USBS".utf8))
    }
}
