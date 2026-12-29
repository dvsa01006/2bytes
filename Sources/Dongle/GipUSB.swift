import Foundation
import IOKit
import IOUSBHost

/// GIP over the vendor-class USB interface, using the system IOUSBHost framework.
///
/// The Wuchang receiver declares device class FF. macOS has no driver for it and
/// leaves it unconfigured, so its interfaces are absent from the registry until
/// SET_CONFIGURATION is issued here. Seen on 5.2.1 with the controller switched on:
/// after that the receiver re-enumerates as HID 3537:1022 in under a second.
final class USBGipLink: GipLink {
    enum Failure: LocalizedError {
        case deviceMissing
        case interfaceMissing
        case endpointsMissing
        case closed
        case writeTimeout
        case usb(String)

        var errorDescription: String? {
            switch self {
            case .deviceMissing: return t("Приёмник больше не подключён.", "The dongle is no longer connected.")
            case .interfaceMissing: return t("Интерфейс Xbox GIP (FF/47/D0) не появился.", "The Xbox GIP interface (FF/47/D0) did not appear.")
            case .endpointsMissing: return t("У интерфейса GIP нет ожидаемых каналов обмена.", "The GIP interface lacks the expected endpoints.")
            case .closed: return t("USB-подключение закрыто.", "The USB connection is closed.")
            case .writeTimeout: return t("USB-устройство не приняло пакет.", "The USB device did not accept a packet.")
            case .usb(let message): return t("Ошибка USB: \(message)", "USB error: \(message)")
            }
        }
    }

    private let device: IOUSBHostDevice
    private let interface: IOUSBHostInterface
    private let second: IOUSBHostInterface?
    private let input: IOUSBHostPipe
    private let output: IOUSBHostPipe
    private let condition = NSCondition()
    private var inbox: [[UInt8]] = []
    private var failure: Error?
    private var closed = false
    private let trace: (String) -> Void

    /// Opens one exact registry entry. The caller has already checked VID:PID.
    ///
    /// `staysXbox` selects alternate setting 1 of interface 1, as the descriptors offer it. By the
    /// code of 5.1.9 and 6.19 a receiver that gets this request stays in its Xbox mode; without it
    /// 6.19 becomes an Xbox 360 gamepad about a second after SET_CONFIGURATION.
    init(registryID: UInt64, staysXbox: Bool = false, trace: @escaping (String) -> Void = { _ in }) throws {
        self.trace = trace
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(registryID))
        guard service != 0 else { throw Failure.deviceMissing }
        defer { IOObjectRelease(service) }
        do {
            let device = try IOUSBHostDevice(__ioService: service, options: [], queue: nil, interestHandler: nil)
            do {
                if case let found = Self.gipInterface(of: service), found != 0 {
                    IOObjectRelease(found)
                } else {
                    trace("SET_CONFIGURATION 1")
                    try device.__configure(withValue: 1, matchInterfaces: true)
                    trace("configured")
                }
                // First, because the countdown is already running. Without it the caller still has a second.
                var second: IOUSBHostInterface?
                if staysXbox {
                    do {
                        second = try Self.openInterface(of: service, number: 1, trace: trace)
                        try second?.selectAlternateSetting(1)
                        trace("interface 1 alternate setting 1")
                    } catch { trace("interface 1: \(error as NSError)") }
                }
                self.second = second
                let interface: IOUSBHostInterface
                do { interface = try Self.openInterface(of: service, trace: trace) } catch {
                    second?.destroy()
                    throw error
                }
                do {
                    let (inAddress, outAddress) = try Self.endpoints(of: interface)
                    input = try interface.copyPipe(withAddress: inAddress)
                    output = try interface.copyPipe(withAddress: outAddress)
                } catch {
                    interface.destroy()
                    second?.destroy()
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
        try listen()
    }

    deinit { close() }

    func close() {
        condition.lock()
        let wasClosed = closed
        closed = true
        condition.broadcast()
        condition.unlock()
        guard !wasClosed else { return }
        interface.destroy()
        second?.destroy()
        device.destroy()
    }

    func send(_ packet: [UInt8]) throws {
        trace("OUT " + Self.summary(packet))
        let done = DispatchSemaphore(value: 0)
        var status = kIOReturnSuccess
        var count = 0
        do {
            try output.enqueueIORequest(with: NSMutableData(data: Data(packet)), completionTimeout: 0) {
                status = $0
                count = $1
                done.signal()
            }
        } catch { throw Failure.usb(error.localizedDescription) }
        guard done.wait(timeout: .now() + 1) == .success else {
            try? output.__abort(with: .synchronous)
            throw Failure.writeTimeout
        }
        guard status == kIOReturnSuccess, count == packet.count else { throw Failure.usb(Self.code(status)) }
    }

    func receive(timeout: TimeInterval) throws -> [UInt8]? {
        condition.lock()
        defer { condition.unlock() }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while inbox.isEmpty {
            if let failure { throw failure }
            if closed { throw Failure.closed }
            let left = deadline - ProcessInfo.processInfo.systemUptime
            guard left > 0 else { return nil }
            _ = condition.wait(until: Date().addingTimeInterval(min(left, 0.25)))
        }
        return inbox.removeFirst()
    }

    private func listen() throws {
        let buffer = NSMutableData(length: 64)!
        do {
            try input.enqueueIORequest(with: buffer, completionTimeout: 0) { [weak self] status, count in
                self?.received(status, Array(Data(referencing: buffer).prefix(count)))
            }
        } catch { throw Failure.usb(error.localizedDescription) }
    }

    private func received(_ status: IOReturn, _ bytes: [UInt8]) {
        trace(status == kIOReturnSuccess ? "IN  " + Self.summary(bytes) : "IN failed " + Self.code(status))
        condition.lock()
        if status == kIOReturnSuccess { inbox.append(bytes) } else { failure = Failure.usb(Self.code(status)) }
        let proceed = status == kIOReturnSuccess && !closed
        condition.broadcast()
        condition.unlock()
        guard proceed else { return }
        do { try listen() } catch {
            condition.lock()
            failure = error
            condition.broadcast()
            condition.unlock()
        }
    }

    /// Packets carry the vendor's firmware and the numbers the session key is made of, so a
    /// journal gets only the two frame headers and the length. `GipSession.note` names the requests.
    static func summary(_ packet: [UInt8]) -> String {
        packet.prefix(12).map { String(format: "%02X", $0) }.joined() + " \(packet.count)"
    }

    private static func code(_ status: IOReturn) -> String {
        String(format: "0x%08X", UInt32(bitPattern: status))
    }

    /// The interface appears shortly after configuration and is not always ready at once.
    private static func openInterface(of device: io_service_t, number: Int = 0, trace: (String) -> Void) throws -> IOUSBHostInterface {
        let deadline = Date().addingTimeInterval(number == 0 ? 2 : 0.1)
        var last: Error = Failure.interfaceMissing
        var reported = ""
        repeat {
            let found = gipInterface(of: device, number: number)
            if found != 0 {
                defer { IOObjectRelease(found) }
                do {
                    let interface = try IOUSBHostInterface(__ioService: found, options: [], queue: nil, interestHandler: nil)
                    trace("interface open")
                    return interface
                } catch {
                    last = error
                    let text = "\(error as NSError)"
                    if text != reported { trace("interface not ready: \(text)"); reported = text }
                }
            }
            Thread.sleep(forTimeInterval: 0.001)
        } while Date() < deadline
        throw last
    }

    /// Returns a retained FF/47/D0 interface service with this number, or 0.
    private static func gipInterface(of device: io_service_t, number wanted: Int = 0) -> io_service_t {
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &iterator) == KERN_SUCCESS else { return 0 }
        defer { IOObjectRelease(iterator) }
        while case let child = IOIteratorNext(iterator), child != 0 {
            func number(_ key: String) -> Int? {
                (IORegistryEntryCreateCFProperty(child, key as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? NSNumber)?.intValue
            }
            if number("bInterfaceClass") == 0xFF, number("bInterfaceSubClass") == 0x47,
               number("bInterfaceProtocol") == 0xD0, number("bInterfaceNumber") == wanted { return child }
            IOObjectRelease(child)
        }
        return 0
    }

    private static func endpoints(of interface: IOUSBHostInterface) throws -> (Int, Int) {
        let configuration = interface.configurationDescriptor
        let descriptor = interface.interfaceDescriptor
        var input: Int?, output: Int?
        var current: UnsafePointer<IOUSBDescriptorHeader>?
        while let endpoint = IOUSBGetNextEndpointDescriptor(configuration, descriptor, current) {
            let address = Int(endpoint.pointee.bEndpointAddress)
            if endpoint.pointee.bmAttributes & 3 == 3 {
                if address & 0x80 != 0 { input = input ?? address } else { output = output ?? address }
            }
            current = UnsafeRawPointer(endpoint).assumingMemoryBound(to: IOUSBDescriptorHeader.self)
        }
        guard let input, let output else { throw Failure.endpointsMissing }
        return (input, output)
    }
}
