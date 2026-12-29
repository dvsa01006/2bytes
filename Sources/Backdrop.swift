import SwiftUI

/// Slow red and blue light behind the window, with large blurred marks drifting in it
/// as if seen through frosted glass.
struct Backdrop: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme

    fileprivate static let red = Color(red: 0.93, green: 0.13, blue: 0.20), blue = Color(red: 0.12, green: 0.36, blue: 1.0)
    /// The picture never changes its size: a window that grows only uncovers more of it.
    private static let unit = 610.0, height = 960.0
    /// `x` is a share of the width, `y` of `unit` from the top. `blur` grows with the distance.
    fileprivate struct Key { let mark: String, x: Double, y: Double, size: Double, speed: Double, blur: Double, turn: Double }
    private static let keys: [Key] = [
        ("A", 0.09, 0.13, 92, 2.6, -14), ("X", 0.24, 0.27, 74, 4.0, 10), ("apple.logo", 0.27, 0.06, 50, 5.0, -8),
        ("B", 0.91, 0.14, 92, 2.6, 12), ("Y", 0.76, 0.27, 74, 4.0, -10), ("xbox.logo", 0.72, 0.06, 50, 5.0, 8),
        ("dpad.fill", 0.04, 0.45, 80, 3.4, 12), ("gamecontroller.fill", 0.96, 0.46, 84, 3.4, -12),
        ("Y", 0.36, 0.52, 66, 6.0, 8), ("A", 0.64, 0.50, 66, 6.0, -8),
        ("xbox.logo", 0.13, 0.72, 84, 3.0, -10), ("apple.logo", 0.87, 0.73, 88, 3.0, 10),
        ("B", 0.42, 0.80, 80, 6.5, -12), ("X", 0.62, 0.83, 78, 6.5, 12),
        ("Y", 0.05, 0.95, 74, 4.0, 14), ("dpad.fill", 0.29, 0.97, 60, 5.2, -10), ("A", 0.95, 0.96, 74, 4.0, -14),
        ("xbox.logo", 0.60, 1.08, 66, 5.0, 8), ("X", 0.13, 1.17, 84, 3.0, 12), ("Y", 0.82, 1.20, 82, 3.4, -10),
        ("B", 0.40, 1.27, 72, 5.0, -8), ("apple.logo", 0.06, 1.42, 70, 4.0, 8), ("gamecontroller.fill", 0.66, 1.43, 76, 4.0, 10), ("A", 0.93, 1.47, 74, 3.4, 12)
    ].enumerated().map { index, k in Key(mark: k.0, x: k.1, y: k.2, size: k.3, speed: 0.7 + Double(index * 7 % 5) * 0.12, blur: k.4, turn: k.5) }

    var body: some View {
        Color.clear.overlay(alignment: .top) {
            TimelineView(.animation(minimumInterval: 1 / 12, paused: still)) { context in
                let time = still ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 100_000)
                Canvas { canvas, size in
                    let strength = scheme == .dark ? 0.42 : 0.24
                    func light(_ color: Color, _ x: Double, _ y: Double, _ radius: Double) {
                        let center = CGPoint(x: size.width * x, y: Self.unit * y)
                        canvas.fill(Path(CGRect(origin: .zero, size: size)),
                                    with: .radialGradient(Gradient(colors: [color.opacity(strength), color.opacity(strength * 0.35), color.opacity(0)]),
                                                          center: center, startRadius: 0, endRadius: size.width * radius))
                    }
                    light(Self.red, 0.10 + 0.14 * sin(time * 0.23), 0.22 + 0.14 * cos(time * 0.19), 0.62)
                    light(Self.blue, 0.90 + 0.14 * cos(time * 0.21), 0.42 + 0.18 * sin(time * 0.17), 0.66)
                    light(Self.red, 0.70 + 0.20 * sin(time * 0.13 + 2), 1.05 + 0.08 * cos(time * 0.2), 0.40)
                    light(Self.blue, 0.22 + 0.18 * cos(time * 0.15 + 1), 1.02 + 0.08 * sin(time * 0.18), 0.44)
                    for (index, key) in Self.keys.enumerated() {
                        guard let glass = canvas.resolveSymbol(id: index) else { continue }
                        var layer = canvas
                        layer.translateBy(x: size.width * key.x + 12 * sin(time * 0.31 * key.speed + key.x * 9),
                                          y: Self.unit * key.y + 14 * cos(time * 0.27 * key.speed + key.y * 9))
                        layer.rotate(by: .degrees(key.turn + 8 * sin(time * 0.33 * key.speed + key.y * 7)))
                        layer.draw(glass, at: .zero)
                    }
                } symbols: { // Drawn once and then only moved.
                    ForEach(Array(Self.keys.enumerated()), id: \.offset) { index, key in GlassKey(key: key, dark: scheme == .dark).tag(index) }
                }
            }
            .frame(height: Self.height)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// One mark of white frosted glass, lit from the top left and out of focus.
private struct GlassKey: View {
    let key: Backdrop.Key
    let dark: Bool

    var body: some View {
        ZStack {
            mark.foregroundStyle(.black.opacity(dark ? 0.30 : 0.16)).offset(x: key.size * 0.02, y: key.size * 0.07).blur(radius: key.size * 0.05) // Shadow
            mark.foregroundStyle(.white.opacity(dark ? 0.55 : 0.95)).offset(x: -key.size * 0.012, y: -key.size * 0.016) // Bright edge
            mark.foregroundStyle(LinearGradient(colors: [.white.opacity(0.75), .white.opacity(0.30)], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .compositingGroup()
        .padding(key.size * 0.35)
        .blur(radius: key.blur)
        .opacity(dark ? 0.24 : 0.75)
    }

    /// One character is a button letter, anything else a system symbol.
    private var mark: some View {
        (key.mark.count == 1 ? Text(key.mark) : Text(Image(systemName: key.mark))).font(.system(size: key.size, weight: .black, design: .rounded))
    }
}
