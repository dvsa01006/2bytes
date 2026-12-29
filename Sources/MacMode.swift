import Foundation
import IOKit

/// The changed Bluetooth mode of the controller, the one for a Mac and an iPhone.
enum MacMode: String {
    case on, off

    /// The controller connected to this Mac over Bluetooth, if it is one of ours. Only reads what macOS lists.
    /// In the changed mode it calls itself "Xbox Bluetooth Gamepad"; a real Xbox controller has another name.
    static func connected() -> MacMode? {
        let match = IOServiceMatching("IOHIDDevice")
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, match, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            func value(_ key: String) -> Any? { IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
            if let found = of(transport: value("Transport") as? String, vendor: value("VendorID") as? Int, product: value("ProductID") as? Int, name: value("Product") as? String) { return found }
        }
        return nil
    }

    static func of(transport: String?, vendor: Int?, product: Int?, name: String?) -> MacMode? {
        guard let transport, transport.hasPrefix("Bluetooth"), let name else { return nil }
        if vendor == 0x045E, product == 0x02FD, name.hasPrefix("Xbox Bluetooth Gamepad") { return .on }
        return name.hasPrefix("GameSir-G7 Pro") ? .off : nil
    }

    /// Known after this app has written the controller. Unchanged, 2.4.4 may have the mode saved in its settings.
    static func after(_ target: Helper.Target, line: Int) -> MacMode? {
        switch target { case .xbox, .both: return .on; case .stock, .off, .retail: return line == 5 ? .off : nil }
    }
}
