import SwiftUI

/// How to use the app, its version and the risk.
struct InfoView: View {
    let close: () -> Void
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(t("Как прошить геймпад", "How to set up the controller")).font(.title2.weight(.semibold))
                Spacer()
                Text("2bytes \(version)").font(.callout).foregroundStyle(.secondary)
            }
            Text(t("Нужны G7 Pro или G7 Pro Wuchang, заряд выше 30% и кабель USB-C с передачей данных.",
                   "You need a G7 Pro or G7 Pro Wuchang, a battery above 30% and a USB-C data cable."))
            StepList(texts: [
                t("Отметьте iOS. Если программа попросит, скачайте файл.", "Tick iOS. Download the file if the app asks for it."),
                t("Выньте донгл из Mac. Включите на геймпаде режим донгла: переключатель сзади, не Bluetooth. Выключите геймпад. Кабель пока не вставляйте.", "Unplug the dongle from the Mac. Set the controller to dongle mode with the switch on the back, not Bluetooth. Turn the controller off. Do not plug the cable in yet."),
                t("Нажмите «Включить режим для Mac и iPhone» и введите пароль Mac.", "Click “Turn On the Mode for Mac and iPhone” and enter your Mac password."),
                t("Когда программа попросит, сделайте так, как на картинке. Вставив кабель, продолжайте удерживать кнопки 5 секунд. Геймпад останется тёмным.", "When the app asks, do what the picture shows. After plugging in the cable, keep holding the buttons for 5 seconds. The controller stays dark."),
                t("Про съёмный диск ответьте «Разрешить». Если диск не читается, нажмите «Игнорировать», а не «Инициализировать».", "Allow access to the removable volume. If the disk is unreadable, click Ignore, never Initialize."),
                t("Дождитесь «Готово». До этого не вынимайте кабель и не закрывайте крышку.", "Wait for “Done”. Until then, do not unplug the cable or close the lid."),
                t("Поставьте переключатель на Bluetooth, забудьте старое устройство и подключите «Xbox Bluetooth Gamepad».", "Set the switch to Bluetooth, forget the old device and connect “Xbox Bluetooth Gamepad”.")
            ])
            ButtonCombo(compact: true)
            Text(Helper.reset).font(.callout)
            Label(t("Это бета. Геймпад можно сломать, прошивку вы меняете на свой риск.", "This is a beta. The controller can be broken: you change the firmware at your own risk."), systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button(t("Копии и журналы", "Copies and Journals"), action: Job.showFolder).buttonStyle(.link)
                Spacer()
                Button(t("Понятно", "Got It"), action: close).keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24).frame(width: 580)
    }
}

struct StepList: View {
    let texts: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(texts.enumerated()), id: \.offset) { index, text in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(index + 1)").font(.callout.weight(.semibold).monospacedDigit()).foregroundStyle(Style.accent)
                    Text(text).multilineTextAlignment(.leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14).background(Style.panel, in: RoundedRectangle(cornerRadius: 12)).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}
