// Draws AppIcon.icns in the style of the window: dark, red and blue light, frosted glass.
// swiftc -parse-as-library icon.swift -o icon && ./icon AppIcon.iconset && iconutil -c icns AppIcon.iconset
import SwiftUI

struct Glass<Mark: View>: View {
    let size: Double
    @ViewBuilder let mark: Mark
    var body: some View {
        ZStack {
            mark.foregroundStyle(.black.opacity(0.55)).offset(y: size * 0.05).blur(radius: size * 0.045)
            mark.foregroundStyle(.white).offset(x: -size * 0.008, y: -size * 0.011)
            mark.foregroundStyle(LinearGradient(colors: [Color(white: 0.97), Color(red: 0.62, green: 0.66, blue: 0.80)], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .compositingGroup()
    }
}

struct Icon: View {
    private func letter(_ text: String, _ size: Double, _ x: Double, _ y: Double, _ turn: Double, _ blur: Double) -> some View {
        Text(text).font(.system(size: size, weight: .black, design: .rounded))
            .foregroundStyle(LinearGradient(colors: [.white.opacity(0.75), .white.opacity(0.3)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .rotationEffect(.degrees(turn)).blur(radius: blur).opacity(0.30).position(x: x, y: y)
    }
    var body: some View {
        ZStack {
            Color(red: 0.075, green: 0.075, blue: 0.105)
            RadialGradient(colors: [Color(red: 0.93, green: 0.13, blue: 0.20).opacity(0.85), .clear], center: UnitPoint(x: 0.08, y: 0.22), startRadius: 0, endRadius: 600)
            RadialGradient(colors: [Color(red: 0.12, green: 0.36, blue: 1).opacity(0.85), .clear], center: UnitPoint(x: 0.94, y: 0.74), startRadius: 0, endRadius: 620)
            letter("A", 230, 130, 150, -14, 5); letter("B", 230, 700, 140, 12, 5)
            letter("X", 230, 125, 690, 10, 5); letter("Y", 230, 700, 690, -10, 5)
            Glass(size: 470) { Text("2b").font(.system(size: 500, weight: .black, design: .rounded)).tracking(-18) }.offset(y: -12)
            RoundedRectangle(cornerRadius: 185, style: .continuous).strokeBorder(LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom), lineWidth: 5)
        }
        .frame(width: 824, height: 824)
        .clipShape(RoundedRectangle(cornerRadius: 185, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 14, y: 10)
        .frame(width: 1024, height: 1024)
    }
}

@main struct Draw {
    @MainActor static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let renderer = ImageRenderer(content: Icon())
                renderer.scale = Double(size * scale) / 1024
                let png = NSBitmapImageRep(cgImage: renderer.cgImage!).representation(using: .png, properties: [:])!
                try png.write(to: folder.appendingPathComponent("icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"))
            }
        }
    }
}
