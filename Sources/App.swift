import AppKit
import SwiftUI

@main
enum Entry {
    @MainActor static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == Helper.argument { Helper.main(Array(arguments.dropFirst())) }
        TwoBytesApp.main()
    }
}

struct TwoBytesApp: App {
    @NSApplicationDelegateAdaptor(QuitGuard.self) private var quitGuard
    @StateObject private var model = Model()
    @StateObject private var home = Home()
    @StateObject private var painter = Painter()
    @StateObject private var dongle = ReceiverFlow { stage, edition, report in
        if stage == nil { Thread.sleep(forTimeInterval: 1.5) } // The receiver may have just been plugged in.
        return try ReceiverJob(copy: ReceiverJob.saved()).run(stage, edition: edition, report: report)
    }

    var body: some Scene {
        Window("2bytes", id: "main") {
            MainView(model: model, home: home, dongle: dongle, painter: painter)
                .task {
                    QuitGuard.busy = { model.busy || dongle.busy || painter.busy }
                    home.reloadFiles()
                    while !Task.isCancelled {
                        home.listen(allowed: !model.busy && !dongle.busy && !painter.busy)
                        if !model.busy { home.look() }
                        if home.refresh() { dongle.refreshed(receiver: (home.receiver ?? home.retailDongle)?.id, xbox360: home.converted && !home.empty, retail: home.runsRetail && !home.empty, empty: home.empty) }
                        do { for _ in 0..<4 { try await Task.sleep(for: .milliseconds(250)); home.glance() } } catch { break }
                    }
                }
                .onChange(of: dongle.phase) { _, phase in if case .done = phase { home.dongleDone = true; home.openStep = 2 } }
                .onChange(of: model.phase) { _, phase in
                    guard case .done(let changed) = phase else { return }
                    home.openStep = nil
                    home.didWrite(model.target, changed: changed, line: model.line)
                }
                .onChange(of: model.busy || dongle.busy || painter.busy) { _, busy in
                    // The window stays while memory is being changed.
                    for window in NSApplication.shared.windows where window.title == "2bytes" {
                        if busy { window.styleMask.remove(.closable) } else { window.styleMask.insert(.closable) }
                    }
                }
        }
        .windowResizability(.contentSize)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

/// Keeps the app open while memory is being changed.
@MainActor
final class QuitGuard: NSObject, NSApplicationDelegate {
    static var busy: () -> Bool = { false }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard Self.busy() else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = t("Идёт запись или проверка", "Work is in progress")
        alert.informativeText = t("Дождитесь окончания. Закрыть программу сейчас нельзя.", "Wait until it is finished. The app cannot quit now.")
        alert.runModal()
        return .terminateCancel
    }
}

struct MainView: View {
    @ObservedObject var model: Model
    @ObservedObject var home: Home
    @ObservedObject var dongle: ReceiverFlow
    @ObservedObject var painter: Painter

    var body: some View {
        VStack(spacing: 0) {
            Artwork(edition: home.edition, light: light, caption: padActive || painter.phase != .ready ? t("Геймпад", "Controller") : dongleActive ? t("Донгл", "Dongle")
                : home.awaitsPress ? t("G7 Pro Wuchang: донгл. Нажмите A на геймпаде, чтобы проверить связь", "G7 Pro Wuchang: dongle. Press A on the controller to check the link") : nil,
                    look: home.cover).padding(.top, 10)
            VStack(spacing: 0) { content }.frame(maxWidth: .infinity, minHeight: 330, alignment: .top)
            Text(t("Неофициальная программа, не связана с GameSir, Microsoft и Apple. Прошивку вы меняете на свой риск.",
                   "Unofficial, not affiliated with GameSir, Microsoft or Apple. You change the firmware at your own risk."))
                .font(.caption).foregroundStyle(.secondary).padding(.top, 16)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 36).padding(.bottom, 20)
        .frame(width: 640)
        .fixedSize(horizontal: false, vertical: true)
        .background { Backdrop() }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .toolbar { Button(t("Инфо", "Info"), systemImage: "info.circle") { home.showsInfo = true }.help(t("Инфо", "Info")) }
        .sheet(isPresented: $home.showsInfo) { InfoView { home.showsInfo = false } }
        .confirmationDialog(question(model.asking), isPresented: Binding(get: { model.asking != nil }, set: { if !$0 { model.asking = nil } }), presenting: model.asking) { target in
            Button(target == .xbox || target == .both ? t("Включить", "Turn On") : target == .stock || target == .off ? home.goals.contains(.factory) ? t("Вернуть", "Restore") : home.goals.contains(.ios) ? t("Выключить", "Turn Off") : t("Прошить", "Write") : t("Прошить", "Write")) { model.start(target) }
            Button(t("Отмена", "Cancel"), role: .cancel) {}
        } message: { target in Text(warning(target)) }
        .confirmationDialog(question(dongle.asking), isPresented: Binding(get: { dongle.asking != nil }, set: { if !$0 { dongle.asking = nil } }), presenting: dongle.asking) { wish in
            Button(wish == .old && home.goals.contains(.factory) ? t("Вернуть", "Restore") : t("Прошить", "Write")) {
                dongle.start(wish, home.firmware, on: (home.receiver ?? home.retailDongle)?.id, quick: home.quick, replacing: home.replacing)
            }
            Button(t("Отмена", "Cancel"), role: .cancel) {}
        } message: { wish in Text(warning(wish)) }
    }

    private func question(_ target: Helper.Target?) -> String {
        switch target {
        case .stock, .off: return home.goals.contains(.factory) ? t("Вернуть геймпад?", "Restore the controller?")
            : home.goals.contains(.ios) ? t("Выключить режим для Mac и iPhone?", "Turn off the mode for Mac and iPhone?") : t("Прошить геймпад 5.4.4?", "Write 5.4.4 to the controller?")
        case .retail: return t("Поставить магазинную 2.4.4?", "Install the retail 2.4.4?")
        default: return t("Включить режим для Mac и iPhone?", "Turn on the mode for Mac and iPhone?")
        }
    }

    private func question(_ wish: ReceiverFlow.Wish?) -> String {
        switch wish {
        case .old: return home.goals.contains(.factory) ? t("Вернуть донгл?", "Restore the dongle?") : t("Настроить донгл для Xbox One и Series?", "Set up the dongle for Xbox One and Series?")
        case .retail: return t("Поставить магазинную 1.5.2?", "Install the retail 1.5.2?")
        default: return home.goals.contains(.factory) ? t("Вернуть донгл?", "Restore the dongle?") : home.console == .series ? t("Настроить донгл для Xbox One и Series?", "Set up the dongle for Xbox One and Series?") : t("Настроить донгл для Xbox 360?", "Set up the dongle for Xbox 360?")
        }
    }

    private func warning(_ target: Helper.Target) -> String {
        switch target {
        case .xbox, .both: return t("Программа сохранит копию памяти, оставит рядом запасную прошивку и включит режим в рабочей. Это бета: на прошивке 5.4.4 способ проверен на одном геймпаде, на 2.4.4 ещё ни на одном. Риск сломать геймпад есть. Заряд должен быть выше 30%.",
                             "The app saves a copy of the memory, keeps a spare firmware and turns the mode on in the active one. This is a beta: with 5.4.4 the method was tested on one controller, with 2.4.4 on none yet. There is a risk of breaking yours. The battery should be above 30%.")
        case .off: return t("Программа вернёт рабочую прошивку без изменений. Геймпад будет подключаться как раньше. Настройки не изменятся.", "The app puts the unchanged firmware back. The controller connects as it did before. The settings stay.")
        case .stock: return t("Программа поставит обычную прошивку 5.4.4. Геймпад будет подключаться как раньше, а режим для Mac и iPhone выключится. Настройки не изменятся.",
                              "The app writes the stock 5.4.4 firmware. The controller connects as it did before, and the mode for Mac and iPhone turns off. The settings stay.")
        case .retail: return t("Программа сохранит копию памяти и запишет официальную прошивку обычного G7 Pro. Рядом останется запасная прошивка. Донгл тоже нужен с 1.5.2, иначе они могут не связаться. По воздуху с Xbox такая пара не работает. Проверено на одном комплекте.",
                               "The app saves a copy of the memory and writes the official firmware of an ordinary G7 Pro. A spare firmware stays beside it. The dongle needs 1.5.2 too, or they may not connect. Such a pair does not work with an Xbox wirelessly. Tried on one set.")
        }
    }

    private func warning(_ wish: ReceiverFlow.Wish) -> String {
        switch wish {
        case .old: return t("Программа отключит новую прошивку и вернёт память как в копии. Донгл придётся вынуть и вставить, может быть, несколько раз. Проверено на одном донгле.",
                            "The app turns the new firmware off and restores the memory from the copy. You will have to replug the dongle, perhaps several times. Tried on one dongle.")
        case .new: return t("Это займёт около пяти минут, для нового донгла около десяти. Рядом останется запасная прошивка. Донгл, возможно, придётся вынуть и вставить несколько раз. Если новая прошивка запустится и зависнет, вернуть донгл не получится. Проверено на одном донгле.",
                            "This takes about five minutes, or ten for a new dongle. A spare firmware stays beside the new one. You may have to replug the dongle several times. If the new firmware starts and hangs, the dongle cannot be restored. Tried on one dongle.")
        case .retail: return t("Программа отключит нынешнюю прошивку и запишет официальную от обычного G7 Pro. Это займёт около шести минут, донгл придётся вынуть и вставить несколько раз. Рядом останется запасная прошивка. По воздуху с Xbox магазинный донгл не работает. Проверено на одном комплекте.",
                               "The app turns the present firmware off and writes the official one of an ordinary G7 Pro. This takes about six minutes, and you will have to replug the dongle several times. A spare firmware stays beside it. A retail dongle does not work with an Xbox wirelessly. Tried on one set.")
        }
    }

    // MARK: State

    private var padActive: Bool { model.phase != .ready }
    private var dongleActive: Bool { dongle.phase != .ready }
    private var light: Artwork.Light {
        if padActive {
            switch model.phase { case .done: return .on; case .failed: return .bad; default: return .busy }
        }
        switch painter.phase {
        case .ready: break
        case .done: return .on
        case .failed: return .bad
        default: return .busy
        }
        switch dongle.phase {
        case .ready: return home.edition != nil ? .on : .off
        case .done: return .on
        case .failed: return .bad
        default: return .busy
        }
    }

    @ViewBuilder private var content: some View {
        if padActive { pad } else if dongleActive { stick } else if painter.phase != .ready { paint } else { choice }
    }

    // MARK: First screen

    private var choice: some View {
        let console = home.console != nil
        return VStack(spacing: 10) {
            Text(t("Где будете играть?", "Where will you play?")).font(.title2.weight(.semibold))
            HStack(spacing: 10) { ForEach(Goal.allCases, id: \.self, content: tile) }
            if home.goals.contains(.factory) {
                Picker(t("Какой G7 Pro вы купили?", "Which G7 Pro did you buy?"), selection: $home.soldAsWuchang) {
                    Text(t("Обычный, любого цвета", "Ordinary, any colour")).tag(false)
                    Text("Wuchang").tag(true)
                }
                .pickerStyle(.segmented).fixedSize()
            }
            if home.goals.isEmpty { note(t("Отметьте, где будете играть.", "Tick where you will play.")) }
            // The dongle comes first: a console needs it, and the controller must be off meanwhile.
            if console { stage(1, t("Донгл", "Dongle"), "externaldrive.connected.to.line.below", done: dongleReady) { dongleChoice } }
            if !home.goals.isEmpty { stage(2, t("Геймпад", "Controller"), "gamecontroller", done: home.padReady == true, missing: home.padReady == false) { padChoice } }
            // The colour is for Nexus, which has nothing to do with a Mac or an iPhone.
            if home.goals != [.ios] { extras }
        }
    }

    private var dongleReady: Bool { home.dongleDone || home.retail && home.runsRetail || home.console == .xbox360 && home.converted || home.seriesReady && !dongle.unsure }

    /// A finished step has a check mark in place of the arrow and cannot be opened: there is nothing to do in it.
    private func stage(_ number: Int, _ name: String, _ symbol: String, done: Bool, missing: Bool = false, @ViewBuilder content: () -> some View) -> some View {
        let shown = home.console == nil ? number - 1 : number
        let open = home.opened(dongle: dongleReady, pad: home.padReady == true) == number
        let row = HStack(spacing: 8) {
            Text(t("Этап \(shown)", "Step \(shown)")).foregroundStyle(Style.accent)
            Label(name, systemImage: symbol)
            Spacer()
            if missing { Label(t("Не готово", "Not done"), systemImage: "exclamationmark.circle").foregroundStyle(.orange) }
            if done {
                // The only thing left to do with the mode for a Mac and an iPhone.
                if number == 2, home.goals.contains(.ios) {
                    Button(t("Выключить режим", "Turn the mode off")) { model.asking = home.console != nil ? .stock : .off }.buttonStyle(.link).font(.callout)
                }
                Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(Style.good).accessibilityLabel(t("Готово", "Done"))
            } else { Image(systemName: open ? "chevron.up" : "chevron.down").foregroundStyle(.secondary) }
        }
        .font(.headline).contentShape(Rectangle())
        return VStack(spacing: 10) {
            if done { row } else {
                Button { home.openStep = open ? 0 : number } label: { row }.buttonStyle(.plain).accessibilityValue(open ? t("открыто", "open") : t("закрыто", "closed"))
            }
            if open { content() }
        }
        .padding(.horizontal, 14).padding(.vertical, 11).background(Style.panel, in: RoundedRectangle(cornerRadius: 14)).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private func tile(_ goal: Goal) -> some View {
        let selected = home.goals.contains(goal)
        return Button { home.toggle(goal) } label: {
            VStack(spacing: 5) {
                Image(systemName: goal.symbol).font(.system(size: 22)).frame(height: 28)
                Text(goal.title).font(.headline)
                Text(goal.link).font(.callout)
                Text(goal.detail).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 108)
            .overlay(alignment: .topTrailing) {
                Image(systemName: selected ? "checkmark.square.fill" : "square").font(.system(size: 17))
                    .foregroundStyle(selected ? Style.accent : .secondary).padding(9)
            }
            .background(selected ? Style.accent.opacity(0.24) : Style.panel, in: RoundedRectangle(cornerRadius: 14))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? Style.accent : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(goal.title), \(goal.link), \(goal.detail)")
        .accessibilityAddTraits(selected ? [.isToggle, .isSelected] : .isToggle)
    }

    @ViewBuilder private var padChoice: some View {
        if !model.hasReader { download } else {
            let back = home.goals.contains(.factory)
            let missing = home.retail && !home.hasRetailController
            let mac = home.goals.contains(.ios)
            let target: Helper.Target = home.retail ? .retail : back || !mac ? .stock : home.console != nil ? .both : .xbox
            if mac { macStatus }
            if home.padReady == nil, !mac { note(t("Чтобы проверить прошивку, включите геймпад и подключите его к Mac кабелем.", "To check the firmware, turn the controller on and connect it to the Mac with a cable.")) }
            Button(home.retail ? t("Поставить магазинную 2.4.4", "Install Retail 2.4.4") : back ? t("Вернуть геймпад", "Restore the Controller")
                   : mac ? t("Включить режим для Mac и iPhone", "Turn On the Mode for Mac and iPhone")
                   : t("Прошить геймпад 5.4.4", "Write 5.4.4 to the Controller")) { model.asking = target }
                .buttonStyle(MainButton()).disabled(missing)
            if mac, home.shownMode == nil { Button(t("Уже включён? Выключить", "Already on? Turn it off")) { model.asking = home.console != nil ? .stock : .off }.buttonStyle(.link).font(.callout) }
            if missing {
                note(t("Добавьте файл магазинной прошивки геймпада 2.4.4.", "Add the retail controller firmware file 2.4.4."))
                Button(t("Добавить файл…", "Add File…"), action: addFile)
                if let error = home.fileError { Text(error).foregroundStyle(.red) }
            }
            VStack(spacing: 5) {
                Text(t("Нажмите кнопку выше. Когда программа попросит, сделайте так:", "Click the button above. When the app asks, do this:")).font(.callout)
                ButtonCombo(compact: true)
            }
            note(home.retail ? t("Официальная прошивка обычного G7 Pro. С Xbox она работает только по кабелю.",
                                 "The official firmware of an ordinary G7 Pro. It works with an Xbox by cable only.")
                 : back ? t("Вернёт обычную прошивку 5.4.4, настройки останутся. На настоящем геймпаде возврат ещё не проверялся.",
                          "Restores the stock 5.4.4 firmware and keeps the settings. Going back has not been tried on a real controller yet.")
                 : mac
                 ? t("По Bluetooth геймпад станет Xbox-геймпадом. Подходит любой G7 Pro и G7 Pro Wuchang, нужен кабель USB-C. Проверено на Mac и iPhone с прошивкой 5.4.4, на ПК и с 2.4.4 ещё нет.",
                     "Over Bluetooth the controller becomes an Xbox one. Any G7 Pro or G7 Pro Wuchang fits, with a USB-C cable. Tested on a Mac and an iPhone with firmware 5.4.4, not on a PC or with 2.4.4 yet.")
                 : t("Нужно, если на геймпаде не 5.4.4. Если уже 5.4.4, пропустите этап. Нужен ещё Mac или iPhone? Отметьте и iOS.",
                     "Needed if the controller does not run 5.4.4. If it already does, skip this step. Want a Mac or an iPhone too? Tick iOS as well."))
        }
    }

    private var macStatus: some View {
        let (text, symbol, color): (String, String, Color) = switch home.shownMode {
        case .on: (t("Режим для Mac и iPhone включён", "The mode for Mac and iPhone is on"), "checkmark.circle.fill", Style.good)
        case .off: (t("Режим для Mac и iPhone выключен", "The mode for Mac and iPhone is off"), "minus.circle", .secondary)
        case nil: (t("Режим для Mac и iPhone: статус появится, когда геймпад подключится к Mac по Bluetooth", "The mode for Mac and iPhone: shown once the controller connects to this Mac over Bluetooth"), "questionmark.circle", .secondary)
        }
        return Label(text, systemImage: symbol).font(.callout).foregroundStyle(color)
    }

    @ViewBuilder private var download: some View {
        Button(model.downloading ? t("Скачиваю…", "Downloading…") : t("Скачать нужный файл", "Download the Needed File"), action: model.download)
            .buttonStyle(MainButton()).keyboardShortcut(.defaultAction).disabled(model.downloading)
        note(t("br23loader.bin, 11 КБ, открывает доступ к памяти геймпада. Программа возьмёт его из открытого проекта на GitHub и проверит.",
               "br23loader.bin, 11 KB, gives access to the controller's memory. The app takes it from an open project on GitHub and verifies it."))
        Link(t("Открыть проект", "Open Project"), destination: Job.readerProject)
        if let error = model.downloadError { Text(error).foregroundStyle(.red) }
    }

    /// What the console itself needs.
    @ViewBuilder private var plugin: some View {
        if home.console == .xbox360 {
            VStack(spacing: 3) {
                Text(t("На Xbox 360 нужны BadAvatar или FreeBoot и плагин USB Multi-Hub X360. Проверено с BadAvatar.", "The Xbox 360 needs BadAvatar or FreeBoot and the USB Multi-Hub X360 plugin. Tested with BadAvatar."))
                    .multilineTextAlignment(.center)
                Link(t("Скачать плагин на GitHub", "Get the plugin on GitHub"), destination: URL(string: "https://github.com/FirmshiftLabs/USB-Multi-Hub-X360/releases")!)
            }
            .font(.callout)
        }
    }

    @ViewBuilder private var dongleChoice: some View {
        let obstacle = home.obstacle, back = home.console != .xbox360, hasFile = home.retail ? home.hasRetail : (home.wish == .old || home.hasWuchang) && (home.console != .xbox360 || home.hasFirmware)
        VStack(spacing: 5) {
            Text(t("Геймпад должен быть отключён. Сначала сделайте так:", "The controller must be disconnected. Do this first:")).font(.callout)
            ButtonCombo(compact: true, dongle: true)
        }
        Button(home.retail ? t("Поставить магазинную 1.5.2", "Install Retail 1.5.2") : home.goals.contains(.factory) ? t("Вернуть донгл", "Restore the Dongle") : t("Настроить донгл", "Set Up the Dongle")) { dongle.asking = home.wish }
            .buttonStyle(MainButton()).disabled(obstacle != nil)
        note(obstacle ?? (home.retail ? t("Официальная прошивка обычного G7 Pro. С Xbox по воздуху она не работает.", "The official firmware of an ordinary G7 Pro. It does not work with an Xbox wirelessly.")
                          : back ? home.wish == .old ? t("Программа вернёт прошивку из копии донгла. На Xbox 360 она не работает.", "The app restores the firmware from the dongle's copy. It does not work with an Xbox 360.")
                          : t("Программа поставит прошивку Wuchang. На Xbox 360 она не работает.", "The app installs the Wuchang firmware. It does not work with an Xbox 360.")
                          : t("Проверено на Xbox 360 и Series S, на Xbox One ещё нет.", "Tested on an Xbox 360 and a Series S, not on Xbox One yet.")))
        HStack(spacing: 14) {
            fact(connected, home.receiver != nil || home.converted || home.retailDongle != nil)
            fact(t("Файл прошивки", "Firmware file"), hasFile)
        }
        plugin
        if !hasFile { Button(t("Добавить файл…", "Add File…"), action: addFile) }
        if let error = home.fileError { Text(error).foregroundStyle(.red) }
    }

    private var connected: String {
        if home.converted { return t("Донгл: Xbox 360", "Dongle: Xbox 360") }
        return (home.receiver ?? home.retailDongle).map { t("Донгл \($0.version)", "Dongle \($0.version)") } ?? t("Донгл не вставлен", "No dongle")
    }

    private func fact(_ text: String, _ present: Bool) -> some View {
        Label(text, systemImage: present ? "checkmark.circle.fill" : "circle.dashed")
            .font(.callout).foregroundStyle(present ? Style.good : .secondary)
    }

    // MARK: Colour

    /// What nobody has to do. Opening it closes the steps, so the window stays low.
    private var extras: some View {
        let open = home.openStep == 3
        return VStack(spacing: 10) {
            Button { home.openStep = open ? nil : 3 } label: {
                HStack(spacing: 8) {
                    Label(t("Дополнительно", "More options"), systemImage: "slider.horizontal.3").font(.headline)
                    Text(t("цвет геймпада, по желанию", "controller colour, optional")).font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: open ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? t("открыто", "open") : t("закрыто", "closed"))
            if open {
                HStack(spacing: 8) {
                    Image(systemName: "paintpalette").foregroundStyle(Style.accent)
                    Text(t("Цвет: ", "Colour: ") + (Look.all.first { $0.id == home.look }?.title ?? t("не менять", "keep")))
                    Button(t("Выбрать…", "Choose…")) { home.choosesLook = true }
                        .popover(isPresented: $home.choosesLook, arrowEdge: .bottom) { LookPicker(home: home) }
                }
                if let look = home.toPaint { paintChoice(look) }
                else if home.look == nil { note(t("Выберите цвет, чтобы Nexus показывал его. На работу геймпада он не влияет.", "Choose a colour to show it in Nexus. It does not affect how the controller works.")) }
                else { note(t("Этот цвет уже записан в геймпад.", "This colour is already in the controller.")) }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11).background(Style.panel, in: RoundedRectangle(cornerRadius: 14)).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder private func paintChoice(_ look: String) -> some View {
        Button(t("Записать цвет в геймпад", "Write the Colour to the Controller")) { painter.start(look) { home.didPaint(look) } }.buttonStyle(MainButton())
        ButtonCombo(compact: true, colour: true)
        note(t("Тогда этот цвет покажет и Nexus. Записывайте его после прошивки: она может сбросить цвет. Если Nexus предложит другую прошивку, откажитесь.",
               "Nexus then shows this colour too. Write it after the firmware, which can reset it. If Nexus offers another firmware, decline."))
    }

    @ViewBuilder private var paint: some View {
        switch painter.phase {
        case .ready: EmptyView()
        case .connect:
            title(t("Подключите геймпад", "Connect the controller"))
            ButtonCombo(colour: true).padding(.bottom, 14)
            note(t("Если геймпад просто включился, выньте кабель, выключите его и повторите. Программа ждёт 3 минуты.", "If it just turned on, unplug the cable, turn it off and try again. The app waits for 3 minutes."))
            Button(t("Остановить", "Stop"), action: painter.stop).padding(.top, 14)
        case .working:
            status(t("Записываю цвет", "Writing the colour"), nil, nil)
            warning(t("Не отключайте кабель", "Do not unplug the cable"))
        case .done:
            finished(t("Готово, цвет записан", "Done, the colour is written"))
            steps([t("Выньте кабель, выключите геймпад и включите его снова.", "Unplug the cable, turn the controller off and on again."),
                   t("Вставьте донгл и дождитесь, пока геймпад к нему подключится. Донгл запомнит цвет.", "Plug the dongle in and wait until the controller connects. The dongle remembers the colour."),
                   t("Выньте донгл и вставьте снова.", "Unplug the dongle and plug it back in.")])
            Button(t("Хорошо", "OK"), action: painter.finish).buttonStyle(MainButton()).keyboardShortcut(.defaultAction).padding(.top, 16)
        case .failed(let text, let advice): failed(text, advice, close: painter.finish)
        }
    }

    // MARK: Controller

    @ViewBuilder private var pad: some View {
        switch model.phase {
        case .ready: EmptyView()
        case .password:
            status(t("Введите пароль Mac", "Enter your Mac password"), nil, t("macOS спросит его в своём окне. Оно может называться osascript.", "macOS asks for it in its own window, which may be called osascript."))
        case .working("connect"):
            title(t("Подключите геймпад", "Connect the controller"))
            ButtonCombo().padding(.bottom, 14)
            note(t("Загорелся? Значит, он просто включился: выньте кабель и повторите. Программа ждёт 3 минуты.", "Did it light up? Then it just turned on: unplug it and try again. The app waits for 3 minutes."))
            Button(t("Остановить", "Stop"), action: Job.stop).padding(.top, 14)
        case .working(let step): working(step)
        case .done(let changed):
            finished(!changed ? t("Это уже сделано, менять нечего", "Already done, nothing to change")
                     : model.target == .retail ? t("Готово, на геймпаде магазинная 2.4.4", "Done, the controller has the retail 2.4.4")
                     : model.target == .xbox || model.target == .both ? t("Готово, режим для Mac и iPhone включён", "Done, the mode for Mac and iPhone is on")
                     : home.goals.contains(.ios) ? model.line == 2 ? t("Готово, исходная прошивка возвращена", "Done, the original firmware is back") : t("Готово, режим для Mac и iPhone выключен", "Done, the mode for Mac and iPhone is off") : t("Готово, на геймпаде обычная 5.4.4", "Done, the controller has the stock 5.4.4"))
            steps(model.target == .retail ? [t("Отключите кабель и включите геймпад.", "Unplug the cable and turn the controller on."),
                   t("Если донгл с 1.5.2 его не видит, соедините их заново.", "If the dongle with 1.5.2 does not see it, pair them again.")]
                  : model.target == .stock && !home.goals.contains(.ios) ? [t("Отключите кабель, вставьте донгл и включите геймпад.", "Unplug the cable, plug the dongle in and turn the controller on."),
                   t("Если они не увидели друг друга, соедините их заново.", "If they do not see each other, pair them again.")]
                  : [t("Отключите кабель и поставьте переключатель сзади на Bluetooth.", "Unplug the cable and set the switch on the back to Bluetooth."),
                   t("В настройках Bluetooth забудьте старое устройство.", "In Bluetooth settings, forget the old device."),
                   model.target == .xbox || model.target == .both ? t("Подключите «Xbox Bluetooth Gamepad».", "Connect “Xbox Bluetooth Gamepad”.")
                   : model.line == 2 ? t("Подключите «GameSir-G7 Pro». Если геймпад всё ещё называется «Xbox», попробуйте подержать Xbox + A около 5 секунд.", "Connect “GameSir-G7 Pro”. If it still calls itself “Xbox”, try holding Xbox + A for about 5 seconds.")
                   : t("Подключите «GameSir-G7 Pro».", "Connect “GameSir-G7 Pro”.")])
            note(Helper.reset)
            Button(t("Хорошо", "OK"), action: model.finish).buttonStyle(MainButton()).keyboardShortcut(.defaultAction).padding(.top, 16)
        case .failed(let text, let advice): failed(text, advice, close: model.finish)
        }
    }

    @ViewBuilder private func working(_ step: String) -> some View {
        let titles = ["found": t("Геймпад найден", "Controller found"), "read": t("Читаю память и снимаю копию", "Reading and copying the memory"),
                      "spare": t("Записываю запасную прошивку", "Writing the spare firmware"), "switch": t("Меняю режим Bluetooth", "Changing the Bluetooth mode"),
                      "verify": t("Проверяю всю память", "Verifying the whole memory")]
        status(titles[step] ?? step, model.progress, step == "found" ? t("Если macOS спросит про съёмный диск, нажмите «Разрешить». Если диск не читается, нажмите «Игнорировать».",
                                                                       "If macOS asks about a removable volume, click Allow. If it says that the disk is unreadable, click Ignore.") : nil)
        warning(t("Не отключайте кабель и не закрывайте крышку Mac", "Do not unplug the cable or close the lid"))
    }

    // MARK: Dongle

    @ViewBuilder private var stick: some View {
        switch dongle.phase {
        case .ready: EmptyView()
        case .working(let text):
            status(text, dongle.progress, nil)
            warning(t("Не вынимайте донгл, не закрывайте крышку Mac и не включайте геймпад", "Do not unplug the dongle, close the lid or turn the controller on"))
        case .waiting(let text):
            status(t("Жду донгл", "Waiting for the dongle"), nil, text)
            note(t("Программа ждёт три минуты. Попыток может понадобиться несколько.", "The app waits for three minutes. Several tries may be needed."))
            Button(t("Остановить", "Stop"), action: dongle.cancel).padding(.top, 14)
        case .unplug:
            title(t("Выньте донгл", "Unplug the dongle"))
            note(t("Подождите, пока программа попросит вставить его обратно. Геймпад должен быть выключен и отключён от Mac.", "Wait until the app asks for it again. The controller must be off and disconnected from the Mac."))
            Button(t("Закрыть", "Close"), action: dongle.finish).padding(.top, 14)
        case .plug:
            title(t("Вставьте тот же донгл обратно", "Plug the same dongle back in"))
            note(t("Дальше программа всё сделает сама. Если через минуту ничего не изменилось, проверьте, что геймпад выключен, и вставьте донгл в другой разъём.", "The app does the rest. If nothing changes in a minute, check that the controller is off and try another port."))
            Button(t("Закрыть", "Close"), action: dongle.finish).padding(.top, 14)
        case .done(let text):
            finished(text)
            plugin
            Button(home.console == nil ? t("Хорошо", "OK") : t("Дальше: геймпад", "Next: the Controller"), action: dongle.finish).buttonStyle(MainButton()).keyboardShortcut(.defaultAction).padding(.top, 16)
        case .failed(let text, let advice): failed(text, advice, close: dongle.finish)
        }
    }

    // MARK: Parts

    private func title(_ text: String) -> some View { Text(text).font(.title2.weight(.semibold)).padding(.bottom, 12) }
    private func note(_ text: String) -> some View { Text(text).font(.callout).foregroundStyle(.secondary) }
    private func warning(_ text: String) -> some View { Label(text, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary).padding(.top, 14) }

    @ViewBuilder private func status(_ text: String, _ progress: Double?, _ detail: String?) -> some View {
        title(text)
        Group { if let progress { ProgressView(value: progress) } else { ProgressView().progressViewStyle(.linear) } }.tint(Style.accent)
        if let detail { note(detail).padding(.top, 10) }
    }

    private func finished(_ text: String) -> some View {
        Label { Text(text) } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(Style.good) }.font(.title2.weight(.semibold)).padding(.bottom, 12)
    }

    @ViewBuilder private func failed(_ text: String, _ advice: String, close: @escaping () -> Void) -> some View {
        Label { Text(text) } icon: { Image(systemName: "xmark.octagon.fill").foregroundStyle(.red) }.font(.title3.weight(.semibold)).padding(.bottom, 10)
        Text(advice)
        HStack {
            Button(t("Показать журнал", "Show Journal"), action: Job.showFolder)
            Button(t("Закрыть", "Close"), action: close).keyboardShortcut(.defaultAction)
        }.padding(.top, 16)
    }

    private func steps(_ texts: [String]) -> some View { StepList(texts: texts).padding(.bottom, 12) }

    private func addFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.message = t("Файл прошивки .ufw или копия памяти донгла .bin", "A .ufw firmware file or a .bin memory copy of the dongle")
        if panel.runModal() == .OK { home.add(panel.urls) }
    }
}
