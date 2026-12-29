import SwiftUI

/// Colours the G7 Pro is sold in.
struct Look: Identifiable {
    let id: String, title: String, tint: Color

    static var all: [Look] {
        func look(_ id: String, _ title: String, _ red: Double, _ green: Double, _ blue: Double) -> Look { Look(id: id, title: title, tint: Color(red: red, green: green, blue: blue)) }
        return [look("White", t("Белый", "White"), 0.86, 0.87, 0.89), look("Black", t("Чёрный", "Black"), 0.16, 0.17, 0.19), look("Silver", t("Серебро", "Silver"), 0.66, 0.69, 0.73),
                look("Blue", t("Синий", "Blue"), 0.20, 0.40, 0.80), look("Purple", t("Фиолетовый", "Purple"), 0.48, 0.34, 0.74), look("Orange", t("Оранжевый", "Orange"), 0.90, 0.48, 0.16),
                look("BlackRed", t("Красный", "Red"), 0.80, 0.12, 0.18), look("BlackPink", t("Розовый", "Pink"), 0.88, 0.24, 0.46),
                look("GradientGray", t("Серый градиент", "Gray gradient"), 0.45, 0.47, 0.50), look("GradientPink", t("Розовый градиент", "Pink gradient"), 0.88, 0.58, 0.70),
                look("GradientSilver", t("Серебряный градиент", "Silver gradient"), 0.60, 0.64, 0.70), look("Amazon", "Amazon", 0.25, 0.45, 0.35), look("Aimlabs", "Aimlabs", 0.12, 0.55, 0.58),
                look("MechaBreak", "Mecha Break", 0.36, 0.42, 0.52), look("DragonsDogma", "Dragon's Dogma", 0.42, 0.20, 0.16), look("RuLong", "Ru Long", 0.60, 0.42, 0.18),
                look("GTAOceanBreeze", "GTA Ocean Breeze", 0.20, 0.60, 0.74), look("GTASunsetBoulevard", "GTA Sunset Boulevard", 0.90, 0.44, 0.44),
                look("WuchangFallenFeathers", "Wuchang", 0.11, 0.38, 0.44), look("ZZZ", "Zenless Zone Zero", 0.62, 0.53, 0.10)]
    }

    /// Those with a number that Nexus knows.
    static var writable: [Look] { all.filter { Numbers.known[$0.id] != nil } }
    static func tint(_ id: String) -> Color { all.first { $0.id == id }?.tint ?? .gray }
}

/// All colours, and a way back to the one USB tells.
struct LookPicker: View {
    @ObservedObject var home: Home

    var body: some View {
        VStack(spacing: 10) {
            Text(t("Какой цвет записать", "Colour to write")).font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(104), spacing: 8), count: 4), spacing: 8) {
                ForEach(Look.writable) { look in
                    Button { home.look = look.id; home.choosesLook = false } label: {
                        VStack(spacing: 4) {
                            Artwork.picture(look.id, light: .off).scaleEffect(0.38).frame(width: 88, height: 51)
                            Text(look.title).font(.caption).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .padding(5).frame(width: 104)
                        .background(home.look == look.id ? Style.accent.opacity(0.24) : Style.panel, in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel(look.title).accessibilityAddTraits(home.look == look.id ? .isSelected : [])
                }
            }
            Button(t("Не менять цвет", "Keep the Colour")) { home.look = nil; home.choosesLook = false }.disabled(home.look == nil)
            Text(t("Здесь только цвета, которые можно записать в геймпад. Картинка вверху сменится после записи.", "Only colours that can be written to the controller are here. The picture on top changes after that."))
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14).frame(width: 468)
    }
}
