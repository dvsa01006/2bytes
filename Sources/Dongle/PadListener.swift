import Foundation
import IOKit
import IOUSBHost

/// Tells whether a controller answers through a dongle in Xbox 360 mode. The dongle looks the same
/// with and without one, but passes on its buttons and sticks. Only reads, never sends anything.
final class PadListener: @unchecked Sendable {
    let device: UInt64
    private let interface: IOUSBHostInterface
    private let pipe: IOUSBHostPipe
    private let heard: @Sendable () -> Void

    init?(device: UInt64, heard: @escaping @Sendable () -> Void) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(device))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(service, kIOServicePlane, &children) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(children) }
        while case let child = IOIteratorNext(children), child != 0 {
            defer { IOObjectRelease(child) }
            func number(_ key: String) -> Int? { (IORegistryEntryCreateCFProperty(child, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue }
            // The wired Xbox 360 controller interface.
            guard number("bInterfaceClass") == 0xFF, number("bInterfaceSubClass") == 0x5D else { continue }
            guard let interface = try? IOUSBHostInterface(__ioService: child, options: [], queue: nil, interestHandler: nil) else { return nil }
            guard let pipe = try? interface.copyPipe(withAddress: 0x82) else { interface.destroy(); return nil }
            self.device = device; self.interface = interface; self.pipe = pipe; self.heard = heard
            read()
            return
        }
        return nil
    }

    func close() { interface.destroy() }

    /// A report with a pressed button or a moved stick. The dongle itself repeats an empty one.
    static func isInput(_ report: some Collection<UInt8>) -> Bool {
        report.count >= 14 && Array(report.prefix(2)) == [0x00, 0x14] && report.dropFirst(2).contains { $0 != 0 }
    }

    private func read() {
        let data = NSMutableData(length: 64)!
        try? pipe.enqueueIORequest(with: data, completionTimeout: 0) { [weak self] status, count in
            guard let self, status == kIOReturnSuccess else { return }
            if Self.isInput((data as Data).prefix(count)) { heard() }
            read()
        }
    }
}
