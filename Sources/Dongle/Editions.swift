import Foundation

/// What a USB descriptor says about a device: the edition of its firmware and its part of the set.
/// Vendor version lines: Wuchang 5.x, Zenless Zone Zero 6.x, the ordinary controller 2.x and dongle 1.x.
struct Edition: Equatable {
    enum Kind { case wuchang, zenless, pro }
    let kind: Kind
    /// Name of the picture for this USB ID.
    let cover: String
    let dongle: Bool, controller: Bool
    /// The controller itself is on the cable.
    var cable = false

    static let usual = Edition(kind: .wuchang, cover: "WuchangFallenFeathers", dongle: false, controller: false)

    init?(_ device: USBDevice) {
        let revision = device.revision ?? 0
        switch device.product {
        case 0x10A7: self.init(.wuchang, controller: true)
        case WuchangMode.xbox360Product: self.init(.wuchang, dongle: true)
        case _ where device.usualDongle: self.init(.wuchang, dongle: true)
        case _ where device.retailDongle: self.init(.pro, dongle: true)
        case 0x105D: self.init(.zenless, controller: true)
        case 0x1022:
            // The usual gamepad mode of every edition. The dongle was seen in it only with the controller switched on.
            switch (revision >> 8, revision >> 4 & 0xF) {
            case (5, 1), (5, 2): self.init(.wuchang, dongle: true, controller: true)
            case (5, _): self.init(.wuchang, controller: true)
            case (6, 1): self.init(.zenless, dongle: true, controller: true)
            case (6, _): self.init(.zenless, controller: true)
            case (1, _): self.init(.pro, dongle: true, controller: true)
            case (2, _): self.init(.pro, controller: true)
            default: return nil
            }
        default:
            // The number tells the colour, the revision tells the firmware: a changed controller keeps 5.x with any number.
            if let cover = Self.controllers[device.product] { self.init(kind: revision >> 8 == 5 ? .wuchang : .pro, cover: cover, dongle: false, controller: true) }
            else if let name = device.otherDongle { self.init(name == "G7 Pro" ? .pro : .zenless, dongle: true) }
            else { return nil }
        }
    }

    /// Everything that is connected as one set. The controller decides how it looks.
    static func of(_ devices: [USBDevice]) -> Edition? {
        let found = devices.compactMap(Edition.init)
        guard let look = found.first(where: { $0.controller && !$0.dongle }) ?? found.first else { return nil }
        var set = Edition(kind: look.kind, cover: look.cover, dongle: found.contains(where: \.dongle), controller: found.contains(where: \.controller))
        set.cable = found.contains { $0.controller && !$0.dongle }
        return set
    }

    /// The colour a controller reports. It does so for about a second after it is turned on with the cable,
    /// then takes the number that all editions share.
    static func colour(_ devices: [USBDevice]) -> String? {
        devices.lazy.compactMap { $0.product == 0x10A7 ? usual.cover : controllers[$0.product] }.first
    }
    /// The colour of the number a dongle got from its controller. Nexus tells it the same way.
    /// The Xbox 360 mode has one number for all colours.
    static func dongleColour(_ devices: [USBDevice]) -> String? {
        devices.lazy.compactMap { device in device.product == 0x10FA ? "White" : Numbers.known.first { $0.value.dongle == device.product }?.key }.first
    }
    /// The same set in the colour its controller has shown before.
    func dressed(_ cover: String?) -> Edition {
        guard let cover, kind != .zenless else { return self }
        var set = Edition(kind: kind, cover: cover, dongle: dongle, controller: controller); set.cable = cable; return set
    }

    /// The controller answered through this dongle.
    var withController: Edition { var set = Edition(kind: kind, cover: cover, dongle: dongle, controller: true); set.cable = cable; return set }

    private init(kind: Kind, cover: String, dongle: Bool, controller: Bool) {
        self.kind = kind; self.cover = cover; self.dongle = dongle; self.controller = controller
    }
    private init(_ kind: Kind, dongle: Bool = false, controller: Bool = false) {
        self.init(kind: kind, cover: [.wuchang: "WuchangFallenFeathers", .zenless: "ZZZ", .pro: "White"][kind]!, dongle: dongle, controller: controller)
    }

    private static let controllers: [UInt16: String] = [
        0x1003: "White", 0x109B: "Black", 0x106A: "DragonsDogma", 0x10BA: "Amazon", 0x10E2: "GradientSilver",
        0x10F6: "Silver", 0x10F9: "White", 0x10BF: "Purple", 0x10C2: "Orange", 0x10DE: "Aimlabs"
    ]

    var name: String { switch kind { case .wuchang: return "G7 Pro Wuchang"; case .zenless: return "G7 Pro Zenless Zone Zero"; case .pro: return "G7 Pro" } }
    var parts: String {
        if dongle && cable { return t("донгл и геймпад (кабель)", "dongle and controller (cable)") }
        if dongle && controller { return t("донгл и геймпад (донгл)", "dongle and controller (dongle)") }
        return dongle ? t("только донгл", "dongle only") : t("геймпад (кабель)", "controller (cable)")
    }
}
