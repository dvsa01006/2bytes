import SwiftUI

/// The connected edition. A private build carries the maker's pictures, the public one draws its own.
struct Artwork: View {
    enum Light { case off, busy, on, bad
        var color: Color { switch self { case .off: return .secondary; case .busy: return .orange; case .on: return Style.good; case .bad: return .red } }
    }
    /// Nil: nothing is connected.
    let edition: Edition?
    let light: Light
    /// Replaces what is connected, while the app works with one device.
    var caption: String?
    /// The colour seen last, while nothing is connected.
    var look: String?

    var body: some View {
        VStack(spacing: 7) {
            Self.picture(look ?? (edition ?? .usual).cover, light: light)
            .opacity(edition == nil && caption == nil ? 0.4 : 1)
            .shadow(color: .black.opacity(0.35), radius: 10, y: 5)
            .accessibilityHidden(true)
            HStack(spacing: 7) {
                Circle().fill(light.color).frame(width: 8, height: 8)
                Text(caption ?? edition.map { "\($0.name): \($0.parts)" } ?? t("Донгл и геймпад не подключены по USB", "No dongle or controller on USB"))
            }
            .font(.callout.weight(.medium))
        }
        .padding(.bottom, 10)
    }

    @MainActor @ViewBuilder static func picture(_ cover: String, light: Light) -> some View {
        Group { if let image = image(cover) { Image(nsImage: image).resizable().scaledToFit() } else { pad(Look.tint(cover), light) } }
            .frame(width: 230, height: 132).contentShape(Rectangle())
    }

    @MainActor private static func image(_ name: String) -> NSImage? {
        if let known = images[name] { return known }
        let image = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Covers").flatMap(NSImage.init(contentsOf:))
        images[name] = .some(image)
        return image
    }
    @MainActor private static var images: [String: NSImage?] = [:]

    private static func pad(_ tint: Color, _ light: Light) -> some View {
        ZStack {
            PadShape().fill(tint)
            PadShape().stroke(Color.primary.opacity(0.55), lineWidth: 1.8)
            knob(20, 71, 48, 15); knob(18, 137, 69, 12)
            Image(systemName: "dpad.fill").font(.system(size: 23)).foregroundStyle(Color.primary.opacity(0.55)).position(x: 93, y: 69)
            ForEach(Array([(163.0, 35.0), (163, 61), (150, 48), (176, 48)].enumerated()), id: \.offset) { _, p in
                Circle().fill(Color.primary.opacity(0.55)).frame(width: 9, height: 9).position(x: p.0, y: p.1)
            }
            Circle().fill(light.color).frame(width: 17, height: 17).position(x: 115, y: 41)
        }
    }

    private static func knob(_ inner: CGFloat, _ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.55), lineWidth: 1.8).frame(width: radius * 2, height: radius * 2)
            Circle().fill(Color.primary.opacity(0.55)).frame(width: radius, height: radius)
        }.position(x: x, y: y)
    }
}

private struct PadShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        func c(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        p.move(to: c(64, 23))
        p.addCurve(to: c(115, 25), control1: c(81, 18), control2: c(95, 25))
        p.addCurve(to: c(166, 23), control1: c(135, 25), control2: c(149, 18))
        p.addCurve(to: c(207, 101), control1: c(191, 30), control2: c(205, 77))
        p.addCurve(to: c(177, 112), control1: c(208, 121), control2: c(187, 126))
        p.addCurve(to: c(142, 87), control1: c(166, 97), control2: c(157, 87))
        p.addLine(to: c(88, 87))
        p.addCurve(to: c(53, 112), control1: c(73, 87), control2: c(64, 97))
        p.addCurve(to: c(23, 101), control1: c(43, 126), control2: c(22, 121))
        p.addCurve(to: c(64, 23), control1: c(25, 77), control2: c(39, 30))
        p.closeSubpath()
        return p
    }
}

enum Style {
    static let accent = Color(red: 0.22, green: 0.50, blue: 1.0), good = Color(red: 0.13, green: 0.68, blue: 0.42)
    static let panel = Color.primary.opacity(0.06)
}

struct MainButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).foregroundStyle(enabled ? Color.white : .secondary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(enabled ? Color(red: 0.10, green: 0.33, blue: 0.86).opacity(configuration.isPressed ? 0.8 : 1) : Style.panel, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
    }
}

/// How to enter the boot mode, in pictures: the switch on the back to the dongle, off, hold both buttons, plug in, keep holding.
struct ButtonCombo: View {
    /// Smaller, for the first screen.
    var compact = false
    /// What to do before the dongle is written, not the buttons of the controller.
    var dongle = false
    /// The buttons that open the colour record.
    var colour = false
    private var side: CGFloat { compact ? 32 : 46 }

    var body: some View {
        HStack(alignment: .top, spacing: dongle ? 26 : compact ? 12 : 5) { if dongle { before } else { buttons } }
        .padding(compact ? 10 : 16).frame(maxWidth: .infinity)
        .background(Style.panel, in: RoundedRectangle(cornerRadius: 14)).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(colour ? t("Выньте донгл из Mac. Включите на геймпаде режим донгла и выключите геймпад. Прижмите крестовину вверх-влево, сразу вставьте кабель и держите ещё 5 секунд.", "Unplug the dongle from the Mac. Set the controller to dongle mode and turn it off. Press the D-pad up-left, plug in the cable at once and hold for 5 more seconds.")
                            : dongle ? t("Выключите геймпад. Отсоедините его кабель от Mac. Вставьте донгл в Mac.", "Turn the controller off. Disconnect its cable from the Mac. Plug the dongle into the Mac.")
                            : t("Выньте донгл из Mac. Включите на геймпаде режим донгла: переключатель сзади, не Bluetooth. Выключите геймпад. Зажмите Xbox и Menu, сразу вставьте кабель USB-C и продолжайте удерживать обе кнопки 5 секунд.",
                                "Unplug the dongle from the Mac. Set the controller to dongle mode with the switch on the back, not Bluetooth. Turn the controller off. Hold Xbox and Menu, plug in the USB-C cable at once and keep holding both buttons for 5 seconds."))
    }

    @ViewBuilder private var before: some View {
        part(t("Выключите геймпад", "Turn controller off")) { key("power") }
        arrow
        part(t("Выньте кабель", "Unplug cable")) { key("cable.connector.slash") }
        arrow
        part(t("Вставьте донгл", "Plug in dongle")) { key("mediastick") }
    }

    @ViewBuilder private var buttons: some View {
        part(t("Выньте донгл", "Unplug dongle")) { key("eject.fill") }
        arrow
        part(t("Режим донгл", "Dongle mode")) { key("mediastick") }
        arrow
        part(t("Выключите", "Turn off")) { key("power") }
        arrow
        if colour {
            part(t("Крестовина вверх-влево", "D-pad up-left")) { HStack(spacing: 5) { key("dpad.fill"); key("arrow.up.left") } }
        } else {
            part(t("Зажмите обе", "Hold both")) {
                HStack(spacing: 9) {
                    key("xbox.logo")
                    Image(systemName: "plus").font(.callout.weight(.bold)).foregroundStyle(.secondary)
                    key("line.3.horizontal")
                }
            }
        }
        arrow
        part(t("Сразу кабель", "Cable at once")) { key("cable.connector") }
        arrow
        part(t("Продолжайте\nудерживать 5 с", "Keep holding\nfor 5 s")) { key("timer") }
    }

    private var arrow: some View { Image(systemName: "chevron.right").font(.callout.weight(.semibold)).foregroundStyle(.secondary).frame(height: side) }
    /// Clear glass, like the marks behind the window, but sharp: these have to be read.
    private func key(_ symbol: String) -> some View {
        let mark = Image(systemName: symbol).font(.system(size: side * 0.82, weight: .bold))
        return ZStack {
            mark.foregroundStyle(.black.opacity(0.35)).offset(y: side * 0.05).blur(radius: side * 0.05)
            mark.foregroundStyle(Color.primary.opacity(0.55)).offset(x: -0.6, y: -0.8)
            mark.foregroundStyle(LinearGradient(colors: [.primary.opacity(0.85), .primary.opacity(0.45)], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .frame(height: side)
    }
    private func part(_ caption: String, @ViewBuilder _ icon: () -> some View) -> some View {
        VStack(spacing: compact ? 4 : 7) { icon(); Text(caption.contains("\n") ? caption : caption.replacing(" ", with: "\n", maxReplacements: 1)).font(compact ? .caption : .callout).multilineTextAlignment(.center) }.fixedSize()
    }
}
