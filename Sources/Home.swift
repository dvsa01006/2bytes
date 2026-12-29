import Foundation

/// Where the owner wants to play. It decides which device is changed.
enum Goal: String, CaseIterable {
    case ios, xbox360, series, factory

    var title: String { switch self { case .ios: return "iOS"; case .xbox360: return "Xbox 360"; case .series: return "Xbox One, Series"; case .factory: return t("Заводская", "Factory") } }
    var symbol: String { switch self { case .ios: return "iphone"; case .xbox360: return "gamecontroller"; case .series: return "xbox.logo"; case .factory: return "arrow.counterclockwise" } }
    var usesDongle: Bool { self != .ios }
    var link: String { self == .factory ? t("геймпад и донгл", "controller, dongle") : usesDongle ? t("через донгл", "with the dongle") : t("по Bluetooth", "over Bluetooth") }
    var detail: String {
        switch self {
        case .ios: return t("подходит для ПК и Mac", "also for PC and Mac")
        case .xbox360: return t("и One, и Series", "also One, Series")
        case .series: return t("без Xbox 360", "without Xbox 360")
        case .factory: return " "
        }
    }
}

/// What the first screen knows: the choice, the connected devices and the owner's files.
@MainActor
final class Home: ObservableObject {
    @Published private(set) var goals: Set<Goal>
    @Published private(set) var devices: [USBDevice] = []
    @Published private(set) var hasCopy = false
    @Published private(set) var hasFirmware = false
    @Published private(set) var hasRetail = false
    @Published private(set) var hasWuchang = false
    @Published private(set) var hasRetailController = false
    @Published private(set) var hasWuchangController = false
    /// The set was sold as the Wuchang edition. USB cannot tell: an ordinary one looks the same once it was changed.
    @Published var soldAsWuchang = UserDefaults.standard.bool(forKey: "soldAsWuchang") {
        didSet { UserDefaults.standard.set(soldAsWuchang, forKey: "soldAsWuchang") }
    }
    /// The colour to write into the controller, or nil to keep its own.
    @Published var look = UserDefaults.standard.string(forKey: "look").flatMap({ Numbers.known[$0] == nil ? nil : $0 }) { didSet { UserDefaults.standard.set(look, forKey: "look") } }
    @Published var choosesLook = false
    /// Going back to the firmware of an ordinary G7 Pro.
    var retail: Bool { goals.contains(.factory) && !soldAsWuchang }
    /// Finished since the last choice.
    @Published var dongleDone = false
    @Published var showsInfo = false
    @Published var fileError: String?
    let open: Bool

    init(goals: Set<Goal> = [.ios], devices: [USBDevice] = [], hasCopy: Bool = false, hasFirmware: Bool = false, hasRetail: Bool = false, hasWuchang: Bool = false,
         open: Bool = ReceiverJob.unlocked == Set(ReceiverSwitch.Stage.allCases)) {
        self.goals = goals; self.devices = devices; self.hasCopy = hasCopy; self.hasFirmware = hasFirmware; self.hasRetail = hasRetail; self.hasWuchang = hasWuchang; self.open = open
    }

    /// The dongle holds one firmware at a time, so one Xbox replaces the other.
    /// The step the user opened, or 0 when they closed it. Nil: the first unfinished one opens by itself.
    @Published var openStep: Int?
    /// The open step: 1 the dongle, 2 the controller, 3 the options, 0 none. One at a time: two are taller than a small screen.
    /// A finished step never opens.
    func opened(dongle: Bool, pad: Bool) -> Int {
        let first = console != nil && !dongle ? 1 : pad ? 0 : 2
        guard let chosen = openStep else { return first }
        return chosen == 1 && (dongle || console == nil) || chosen == 2 && pad ? first : chosen
    }

    func toggle(_ goal: Goal) {
        openStep = nil
        dongleDone = false
        if goals.remove(goal) != nil { return }
        // Going back is a choice of its own.
        if goal == .factory { goals = [.factory]; return }
        goals.remove(.factory)
        if goal.usesDongle { goals = goals.filter { !$0.usesDongle } }
        goals.insert(goal)
    }
    var console: Goal? { goals.first(where: \.usesDongle) }

    /// The only device, in the mode in which it can be asked and written.
    var receiver: USBDevice? { devices.count == 1 && devices[0].usualDongle ? devices[0] : nil }
    /// The owner's dongle after going back to the retail firmware, as far as USB tells.
    var retailDongle: USBDevice? { devices.count == 1 && devices[0].retailDongle ? devices[0] : nil }
    var runsRetail: Bool { devices.count == 1 && devices[0].runsRetail }
    /// Back to the owner's copy only where that is asked for.
    var wish: ReceiverFlow.Wish { retail ? .retail : console == .factory && hasCopy ? .old : .new }
    /// The firmware for `wish`.
    var firmware: ReceiverImage.Bundled { retail ? .factory : console == .xbox360 || wish == .old ? .xbox360 : .wuchang }
    /// The receiver runs something else in place of what is asked for.
    var replacing: Bool { console != .xbox360 || retailDongle != nil }
    var edition: Edition? { (linked ? Edition.of(devices)?.withController : Edition.of(devices))?.dressed(colour) }
    /// The colour the controller reported last.
    @Published private(set) var colour = UserDefaults.standard.string(forKey: "colour") { didSet { UserDefaults.standard.set(colour, forKey: "colour") } }
    /// A controller answered through the dongle in Xbox 360 mode. The dongle does not report that
    /// the controller was turned off, so the answer counts for ten minutes.
    @Published private(set) var linked = false
    /// Only a press can show the controller now.
    var awaitsPress: Bool { converted && !linked && listening }
    @Published private var listening = false
    private var heardAt: Date?
    private var listener: PadListener?

    func heard(at now: Date = Date()) { heardAt = now; if converted, !linked { linked = true } }

    /// `allowed`: nothing is being written or checked.
    func listen(allowed: Bool) {
        let wanted = allowed && converted && !empty ? devices[0].id : nil
        if listener?.device != wanted { listener?.close(); listener = nil }
        if let wanted, listener == nil {
            listener = PadListener(device: wanted) { [weak self] in Task { @MainActor in self?.heard() } }
        }
        if listening != (listener != nil) { listening = listener != nil }
    }
    /// The receiver runs the Xbox 360 firmware.
    var converted: Bool { devices.count == 1 && devices[0].product == WuchangMode.xbox360Product }
    /// It runs 5.1.9 or its Xbox 360 variant, which cannot be told apart by USB, or is not there yet.
    var quick: Bool { receiver.map { ReceiverJob.mayLeave($0) && !calm } ?? (retailDongle == nil) }
    /// The Xbox 360 program leaves the usual mode within seconds. One that stays is 5.1.9.
    @Published private(set) var calm = false
    private var arrival: (id: UInt64, at: Date)?

    /// Why the dongle button does nothing now. Nil when it can start.
    var obstacle: String? {
        if retailDongle == nil, let other = devices.lazy.compactMap(\.otherDongle).first {
            return t("Это донгл \(other). Программа меняет только донглы G7 Pro и Wuchang: с этим способ не проверен.", "This is a \(other) dongle. The app changes only G7 Pro and Wuchang ones: the method is not tested with this one.")
        }
        if !open { return t("Запись донгла в этой версии закрыта: возврат прошивки проверен пока только на одном донгле.", "Writing the dongle is locked in this version: going back was tried on one dongle only.") }
        if retail {
            if !hasRetail { return t("Добавьте файл магазинной прошивки донгла 1.5.2.", "Add the retail dongle firmware file 1.5.2.") }
            return nil
        }
        if !hasWuchang, wish != .old { return t("Добавьте файл прошивки донгла Wuchang 5.1.9.", "Add the Wuchang dongle firmware file 5.1.9.") }
        if console == .xbox360, !hasFirmware { return t("Добавьте файл прошивки Wuchang v6.19 для Xbox 360.", "Add the Wuchang v6.19 firmware file for Xbox 360.") }
        if console == .xbox360 {
            if converted { return t("Донгл уже настроен для Xbox 360.", "The dongle is already set up for Xbox 360.") }
            if retailDongle != nil { return nil }
            guard let receiver else { return t("Вставьте донгл в Mac. Геймпад выключите.", "Plug the dongle into the Mac. Turn the controller off.") }
            if ReceiverJob.mayLeave(receiver), !calm { return t("Смотрю, какая прошивка на донгле. Это займёт до десяти секунд.", "Looking which firmware the dongle runs. This takes up to ten seconds.") }
        }
        return nil
    }

    /// The last scan found nothing. `devices` may still hold a dongle in Xbox 360 mode, which
    /// disappears for a second whenever it reconnects.
    private(set) var empty = true
    private var gone: Date?
    private var dongleSeen: Date?

    /// False after a failed scan, which says nothing about what is connected.
    func refresh(at now: Date = Date(), scan: () throws -> [USBDevice] = Scanner.scan) -> Bool {
        guard let found = try? scan() else { return false }
        empty = found.isEmpty
        if !empty { gone = nil } else if converted {
            gone = gone ?? now
            if now.timeIntervalSince(gone!) < 3 { return true }
        }
        if found != devices { devices = found }
        // The Xbox 360 program is away for up to three seconds whenever it reconnects.
        if found.contains(where: { $0.usualDongle || $0.retailDongle || $0.product == WuchangMode.xbox360Product }) { dongleSeen = now }
        else if dongleDone, now.timeIntervalSince(dongleSeen ?? .distantPast) >= 4 { dongleDone = false }
        // Another dongle in its place, faster than that.
        if dongleDone, converted ? console != .xbox360 : retail && !runsRetail && (receiver != nil || retailDongle != nil) { dongleDone = false }
        if let receiver { if arrival?.id != receiver.id { arrival = (receiver.id, now) } } else { arrival = nil }
        let stays = arrival.map { now.timeIntervalSince($0.at) >= 10 } ?? false
        if calm != stays { calm = stays }
        if dongleDone, stays, console == .xbox360 { dongleDone = false }
        notice(found)
        if !converted { heardAt = nil }
        let answers = heardAt.map { now.timeIntervalSince($0) < 600 } ?? false
        if linked != answers { linked = answers }
        return true
    }

    /// Looks for the short moment in which a controller reports its colour. Called more often than `refresh`.
    func glance(scan: () throws -> [USBDevice] = Scanner.scan) { if let found = try? scan() { notice(found) } }
    private func notice(_ found: [USBDevice]) {
        // A controller on the cable tells its own version. Through the dongle only the dongle does.
        for device in found { if let seen = Edition(device), seen.controller, !seen.dongle, let revision = device.revision { keep(revision) } }
        guard let seen = Edition.colour(found) else {
            // The controller on the cable is the one to show, whatever the dongle remembers.
            guard !found.contains(where: { Edition($0).map { $0.controller && !$0.dongle } ?? false }), let seen = Edition.dongleColour(found) else { return }
            // 1004 is also what a dongle starts with, so it does not replace a colour the controller itself has told.
            if seen != colour, colour == nil || colourFromDongle || !found.contains(where: { $0.product == 0x1004 }) { colour = seen; colourFromDongle = true }
            return
        }
        colourFromDongle = false
        if seen != colour { colour = seen }
        if let painted, painted != seen { self.painted = nil } // Another firmware brings its own number.
    }

    private var colourFromDongle = false

    /// The picture on top while nothing is connected. Otherwise `edition` decides. The owner's choice never changes it before it is written.
    var cover: String? { edition == nil ? colour : nil }

    /// The colour this app wrote last, with both numbers.
    @Published private(set) var painted = UserDefaults.standard.string(forKey: "painted") { didSet { UserDefaults.standard.set(painted, forKey: "painted") } }
    /// The chosen colour, if Nexus knows a number for it and it is not in the controller yet.
    var toPaint: String? { look.flatMap { Numbers.known[$0] != nil && $0 != painted ? $0 : nil } }
    func didPaint(_ look: String) { painted = look; colour = look; colourFromDongle = false }
    /// The mode for a Mac and an iPhone: what this app wrote last or what the controller showed over Bluetooth.
    @Published private(set) var macMode = UserDefaults.standard.string(forKey: "macMode").flatMap(MacMode.init) { didSet { UserDefaults.standard.set(macMode?.rawValue, forKey: "macMode") } }
    func look(for mode: () -> MacMode? = MacMode.connected) {
        let seen = mode()
        if let seen, seen != macMode { macMode = seen }
        if overBluetooth != (seen != nil) { overBluetooth = seen != nil }
    }
    @Published private(set) var overBluetooth = false
    /// The controller is on the cable, answers through the dongle or is connected over Bluetooth.
    /// Without it the window shows no status: what is remembered may be about another day.
    var padHere: Bool { overBluetooth || edition?.controller == true }
    /// The mode to show: what is remembered, while the controller is there.
    var shownMode: MacMode? { padHere ? macMode : nil }
    /// This app finished with the controller. 5.4.4 and 2.4.4 do not share the colour record.
    func didWrite(_ target: Helper.Target, changed: Bool, line: Int? = nil) {
        let line = line ?? (target == .retail ? 2 : 5)
        padVersion = line == 2 ? Self.retailVersion : Self.wuchangVersion; macMode = MacMode.after(target, line: line)
        let was = UserDefaults.standard.bool(forKey: "retailPad"), now = line == 2
        UserDefaults.standard.set(now, forKey: "retailPad")
        if changed, was || now { painted = nil }
    }
    /// The version line of the controller, seen over the cable or written by this app last: 5 is the Wuchang one, 2 the retail one.
    var padLine: Int? { padVersion.map { $0 >> 8 } }
    /// The whole version, 0x0544 for 5.4.4.
    @Published private(set) var padVersion = Home.savedVersion() { didSet { UserDefaults.standard.set(padVersion, forKey: "padVersion") } }
    /// Older versions of this app kept only the line. Of the 5.x ones only 5.4.4 can have the mode on.
    private static func savedVersion() -> Int? {
        let saved = UserDefaults.standard
        return saved.object(forKey: "padVersion") as? Int ?? (saved.integer(forKey: "padLine") == 5 && saved.string(forKey: "macMode") == MacMode.on.rawValue ? wuchangVersion : nil)
    }
    static let wuchangVersion = 0x0544, retailVersion = 0x0244
    private func keep(_ revision: UInt16) {
        guard padVersion != Int(revision) else { return }
        padVersion = Int(revision)
        if macMode != nil { macMode = nil } // Another firmware than the one the mode was seen with.
    }
    /// The controller has what the choice needs. Nil while that is not known.
    var padReady: Bool? {
        guard padHere else { return nil }
        if goals.contains(.ios), console != nil, padLine == 2 { return false } // A console needs 5.4.4.
        if goals.contains(.ios) { return macMode.map { $0 == .on } }
        guard let version = padVersion else { return nil }
        if retail { return version == Self.retailVersion }
        if goals.contains(.factory) { return version == Self.wuchangVersion ? macMode.map { $0 == .off } : false }
        // Another 5.x may do as well, but nobody has tried it: no check mark, and the step stays open.
        return version == Self.wuchangVersion ? true : version >> 8 == 5 ? nil : false
    }
    /// The dongle runs the firmware for Series and One already.
    var seriesReady: Bool { console == .series && receiver.map { !ReceiverJob.mayLeave($0) || calm } ?? false }

    func reloadFiles() { ReceiverJob.restoreCopy(); hasCopy = ReceiverJob.saved() != nil; hasFirmware = ReceiverJob.hasFirmware; hasRetail = ReceiverJob.hasRetail; hasWuchang = ReceiverJob.hasWuchang; hasRetailController = ReceiverJob.retailController != nil; hasWuchangController = ReceiverJob.wuchangController != nil }

    func add(_ files: [URL]) {
        fileError = nil
        for file in files { do { try ReceiverJob.add(file) } catch { fileError = error.localizedDescription } }
        reloadFiles()
    }
}
