import Foundation
import IOKit

/// A GameSir device, judged only from its USB descriptor. Nothing is sent to it.
struct USBDevice: Identifiable, Equatable {
    let id: UInt64
    let product: UInt16
    /// bcdDevice: 0x0519 is version 5.1.9.
    let revision: UInt16?

    var version: String { revision.map { String(format: "%X.%X.%X", $0 >> 8, $0 >> 4 & 0xF, $0 & 0xF) } ?? "?" }
    var revisionLabel: String { version }
    /// The program 1.5.2 of an ordinary G7 Pro dongle runs, in whatever USB mode.
    var runsRetail: Bool { revision == 0x0152 }
    /// The same in a mode in which it may be asked. Only the memory shows whether it is the owner's dongle.
    var retailDongle: Bool { g7ProDongle && (revision ?? 0) >> 8 == 1 }

    /// A dongle takes its number from the controller, so the number tells the colour and the revision tells
    /// the firmware: 5.x is the Wuchang family, 1.x the ordinary one. Another GameSir model uses 1004 too.
    private var g7ProDongle: Bool { product == 0x10A8 || OtherReceiver.name(product) == "G7 Pro" || product == 0x1004 && [1, 5].contains((revision ?? 0) >> 8) }
    /// A dongle with the Wuchang firmware in the mode in which it can be asked and written.
    var usualDongle: Bool { product == 0x10A8 ? !retailDongle : g7ProDongle && (revision ?? 0) >> 8 == 5 }
    /// A dongle this app does not change.
    var otherDongle: String? { usualDongle ? nil : product == 0x1004 && g7ProDongle ? "G7 Pro" : OtherReceiver.name(product) }
}

/// USB modes of the G7 Pro Wuchang.
enum WuchangMode {
    /// The receiver with the Xbox 360 firmware. On a Mac it is 10A8 for the first seconds, then 10A9,
    /// and reconnects for about three minutes.
    static let xbox360Product: UInt16 = 0x10A9
}

/// Dongles of the other G7 Pro editions. Their firmware must never be mixed with the Wuchang one.
enum OtherReceiver {
    static func name(_ product: UInt16) -> String? {
        switch product {
        case 0x105E: return "Zenless Zone Zero"
        case 0x109C, 0x106B, 0x10BB, 0x10E3, 0x10F7, 0x10FA, 0x10C1, 0x10C0, 0x10DF: return "G7 Pro"
        default: return nil
        }
    }
}

enum Scanner {
    static func scan() throws -> [USBDevice] {
        var iterator: io_iterator_t = 0
        let result = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator)
        guard result == KERN_SUCCESS else { throw NSError(domain: NSMachErrorDomain, code: Int(result)) }
        defer { IOObjectRelease(iterator) }
        var devices: [USBDevice] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            func number(_ key: String) -> UInt16? {
                (IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.uint16Value
            }
            var id: UInt64 = 0
            guard number("idVendor") == 0x3537, let product = number("idProduct"),
                  IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS else { continue }
            devices.append(USBDevice(id: id, product: product, revision: number("bcdDevice")))
        }
        return devices.sorted { $0.id < $1.id }
    }
}
