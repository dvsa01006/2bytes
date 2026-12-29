import Foundation

/// One stage of `ReceiverSwitch`, or a read-only check, on the connected receiver.
/// Used by the window.
struct ReceiverJob {
    /// Open only in the owner's private build, see build.sh: going back from the Xbox 360 version
    /// has been tried on one real dongle only.
    static let unlocked: Set<ReceiverSwitch.Stage> = {
        #if OWNER
        return Set(ReceiverSwitch.Stage.allCases)
        #else
        return []
        #endif
    }()

    enum Failure: LocalizedError {
        case locked, copy, firmware, device, file, edition, layout, busy
        var errorDescription: String? {
            switch self {
            case .locked: return t("В этой сборке запись закрыта.", "Writing is locked in this build.")
            case .copy: return t("Файл копии изменён: имя не совпадает с SHA-256.", "The copy was changed: its name does not match its SHA-256.")
            case .file: return t("Этот файл не подходит. Нужны прошивки Wuchang 5.1.9 или v6.19 для Xbox 360, магазинные 1.5.2 и 2.4.4 (.ufw), либо копия памяти донгла (.bin).", "This file does not fit. Add the Wuchang v6.19 firmware for Xbox 360, the retail 1.5.2 or 2.4.4 (.ufw), or a memory copy of the dongle (.bin).")
            case .edition: return t("Это копия донгла обычного G7 Pro. Программа пока меняет только донгл Wuchang.", "This is a copy of an ordinary G7 Pro dongle. The app changes only the Wuchang one so far.")
            case .layout: return t("В этой копии прошивка лежит в первой половине памяти. Такое расположение программа пока не поддерживает.", "The firmware in this copy is in the first half of the memory. The app does not support this layout yet.")
            case .busy: return t("С донглом уже работает другое окно 2bytes.", "Another 2bytes window is working with the dongle.")
            case .firmware: return t("Файл прошивки не найден.", "The firmware file was not found.")
            case .device: return t("Нужно ровно одно устройство GameSir: донгл Wuchang. Геймпад выключите и отключите от Mac.", "Exactly one GameSir device is needed: the Wuchang dongle. Turn the controller off and unplug it.")
            }
        }
    }

    /// A full copy of the owner's receiver. Any other works without one.
    let copy: URL?
    /// For the lock, the journals and the fingerprints of receivers.
    var folder = Job.folder
    // Replaced only by tests.
    var pause = Self.settling
    var allowed = Self.unlocked
    var scan: () throws -> [USBDevice] = Scanner.scan
    var firmwareImage: (ReceiverImage.Bundled) -> ReceiverImage? = { Self.image($0) }
    var connect: (USBDevice, Bool, @escaping (String) -> Void) throws -> any GipLink = { try USBGipLink(registryID: $0.id, staysXbox: $1, trace: $2) }

    /// A receiver ignores requests for almost a second after it is plugged in.
    static let settling: useconds_t = 1_100_000
    /// The way back touches only the 32-byte header.
    static func headerOnly(_ stage: ReceiverSwitch.Stage?) -> Bool { stage != .add && stage != .restore }

    /// The newest copy that offers a way back. A copy made after an update does not.
    static func saved(in folder: URL = Job.folder) -> URL? { copies(folder).first(where: usable) }

    private static func usable(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url), named(url, Array(data)), let own = try? ReceiverImage(copy: Array(data)) else { return false }
        return returns(Array(data), own)
    }
    private static func named(_ url: URL, _ bytes: [UInt8]) -> Bool { url.deletingPathExtension().lastPathComponent.hasSuffix(String(Codec.sha256(bytes).prefix(8))) }
    /// Its program is in the second area, which this app never writes.
    private static func returns(_ bytes: [UInt8], _ own: ReceiverImage) -> Bool {
        let start = ReceiverSwitch.area.upperBound
        return Array(bytes[start..<start + own.program.count]) == own.program
    }

    /// The owner's firmware files.
    static let firmware = Job.folder.appendingPathComponent("dongle")
    /// Only a private build carries firmware files. The public one never does, see build.sh.
    static let inside = Bundle.main.resourceURL?.appendingPathComponent("Firmware")
    /// A private build may also carry the copy of the owner's dongle. It is put in place only when there is no other.
    static func restoreCopy(to folder: URL = Job.folder, from inside: URL? = inside) {
        guard saved(in: folder) == nil, let inside, let copy = saved(in: inside) else { return }
        try? add(copy, to: folder)
    }
    static func image(_ file: ReceiverImage.Bundled) -> ReceiverImage? {
        [inside, firmware].compactMap { $0 }.lazy.compactMap { try? file.image(in: $0) }.first
    }
    static var hasFirmware: Bool { image(.xbox360) != nil }
    static var hasWuchang: Bool { image(.wuchang) != nil }
    static var hasRetail: Bool { image(.factory) != nil }
    /// The vendor's file for the controller of an ordinary G7 Pro.
    static var retailController: Data? {
        [inside, firmware].compactMap { $0 }.lazy.compactMap { try? Data(contentsOf: $0.appendingPathComponent(Firmware.Retail.name)) }.first(where: Firmware.Retail.matches)
    }

    /// 5.4.4 for the controller.
    static var wuchangController: Data? {
        [inside, firmware].compactMap { $0 }.lazy.compactMap { try? Data(contentsOf: $0.appendingPathComponent(Firmware.Wuchang.name)) }.first(where: Firmware.Wuchang.matches)
    }

    /// Takes a known firmware file or a full copy of a receiver. Anything else is refused.
    /// The copy added last is the one in use. A damaged file with the same name is replaced.
    static func add(_ file: URL, to folder: URL = Job.folder) throws {
        let firmware = folder.appendingPathComponent("dongle")
        let data = try Data(contentsOf: file), bytes = Array(data), files = FileManager.default
        let target: URL
        if let known = ReceiverImage.Bundled.allCases.first(where: { $0.matches(data) }) {
            target = firmware.appendingPathComponent("\(known.rawValue).ufw")
        } else if Firmware.Retail.matches(data) {
            target = firmware.appendingPathComponent(Firmware.Retail.name)
        } else if Firmware.Wuchang.matches(data) {
            target = firmware.appendingPathComponent(Firmware.Wuchang.name)
        } else if let own = try? ReceiverImage(copy: bytes) {
            target = folder.appendingPathComponent("\(own.identity.product)-\(own.identity.version)-\(Codec.sha256(bytes).prefix(8)).bin")
            guard own.identity.product == "JS_3103_U_DG" else { throw Failure.edition }
            guard returns(bytes, own) else { throw Failure.layout }
        } else { throw Failure.file }
        try files.createDirectory(at: firmware, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if (try? Data(contentsOf: target)) != data { try data.write(to: target, options: .atomic) }
        chmod(target.path, 0o600)
        try files.setAttributes([.creationDate: Date()], ofItemAtPath: target.path)
    }

    /// Copies of a receiver, newest first.
    private static func copies(_ folder: URL) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        func date(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast }
        return files.filter { $0.lastPathComponent.hasPrefix("JS_3103_U_DG-") && $0.pathExtension == "bin" }.sorted { date($0) > date($1) }
    }

    @discardableResult
    func run(_ stage: ReceiverSwitch.Stage?, edition: ReceiverImage.Bundled = .wuchang, report: @escaping (ReceiverSwitch.Event) -> Void) throws -> ReceiverSwitch.State? {
        if let stage, !allowed.contains(stage) { throw Failure.locked }
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled, .suddenTerminationDisabled], reason: "Working with the dongle")
        defer { ProcessInfo.processInfo.endActivity(awake) }
        let bytes = try copy.map { Array(try Data(contentsOf: $0)) }
        if let copy, let bytes { guard Self.named(copy, bytes) else { throw Failure.copy } }
        guard let new = firmwareImage(stage == .quickUndo ? .xbox360 : edition) else { throw Failure.firmware }
        let mine = try bytes.map { try ReceiverBase(copy: $0, program: ReceiverImage(copy: $0)) }
        // What a receiver may go back to: the owner's copy, what this app has seen running, the known files.
        let known = [mine].compactMap { $0 } + ReceiverBase.saved(in: folder) + [.wuchang, .factory].compactMap { firmwareImage($0).map(ReceiverBase.init(known:)) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Held until this stage ends, so two windows never work with one dongle.
        let lock = Darwin.open(folder.appendingPathComponent("dongle.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw Failure.busy }
        defer { Darwin.close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Failure.busy }
        if stage == .quickUndo { return try quickUndo(known, new, report) }

        let devices = try scan()
        guard devices.count == 1, devices[0].usualDongle || devices[0].retailDongle else { throw Failure.device }
        let journal = try Journal(folder: folder, stage: stage?.rawValue ?? "check")
        do {
            journal.write("== USB \(devices[0].revisionLabel)")
            let link = try connect(devices[0], Self.mayLeave(devices[0]), journal.write)
            defer { (link as? USBGipLink)?.close() }
            let session = GipSession(link: link)
            session.note = journal.write
            try session.open()
            func tell(_ event: ReceiverSwitch.Event) {
                if case .progress = event {} else { journal.write("== \(event)") }
                report(event)
            }
            if stage == .move {
                // The Xbox 360 program leaves this USB mode, so a calm one takes the second area.
                guard let calm = edition == .xbox360 ? firmwareImage(.wuchang) ?? firmwareImage(.factory) : new else { throw Failure.firmware }
                guard try base(of: known, session, calm) == nil else { throw ReceiverSwitch.Failure.running }
                guard let xbox = firmwareImage(.xbox360) else { throw Failure.firmware }
                try ReceiverMove(program: calm, refused: xbox, session: session, permit: .secondArea(link), header: .firstArea(link, headerOnly: true)).run(report: tell)
                journal.write("== done")
                return nil
            }
            guard let base = try base(of: known, session, new) else { throw ReceiverSwitch.Failure.single }
            journal.write("== base \(base.header.sum) \(base.whole.sum)")
            let work = ReceiverSwitch(base: base, copy: base == mine ? bytes : nil, new: new, session: session, permit: .firstArea(link, headerOnly: Self.headerOnly(stage)))
            guard let stage else {
                var state = try work.state()
                // Another Wuchang program is as good as 5.1.9. Its version tells it from the Xbox 360 one.
                if edition == .wuchang, state.running == .second, devices[0].usualDongle, !Self.mayLeave(devices[0]) { state.suits = true }
                journal.write("== \(state)")
                return state
            }
            try work.run(stage, report: tell)
            journal.write("== done")
            return nil
        } catch {
            journal.write("== \(error): \(error.localizedDescription)")
            throw error
        }
    }

    /// Reads only. What the receiver can go back to. One that runs from the second area vouches for that
    /// program itself, and its fingerprint is kept before anything is written.
    private func base(of known: [ReceiverBase], _ session: GipSession, _ any: ReceiverImage) throws -> ReceiverBase? {
        let running = try ReceiverUpdate(image: any, session: session).inspect()
        if let found = try ReceiverBase.find(known, session) { return found }
        guard running == .second else { return nil }
        let base = try ReceiverBase(reading: session)
        try base.save(in: folder)
        return base
    }

    /// 5.1.9 and its Xbox 360 variant cannot be told apart by USB.
    static func mayLeave(_ device: USBDevice) -> Bool { device.revision == 0x0519 }

    /// Tries the receiver that is there, then every new connection. Gives up after three minutes
    /// or when the task is cancelled, but never between a request and its answer. Every second
    /// connection goes without the request to stay in the Xbox mode, in case that request is the problem.
    private func quickUndo(_ known: [ReceiverBase], _ new: ReceiverImage, _ report: @escaping (ReceiverSwitch.Event) -> Void) throws -> ReceiverSwitch.State? {
        let journal = try Journal(folder: folder, stage: ReceiverSwitch.Stage.quickUndo.rawValue)
        let end = Date().addingTimeInterval(180)
        var tries: [UInt64: Int] = [:], link: (any GipLink)?
        func close() { (link as? USBGipLink)?.close(); link = nil }
        defer { close() }
        do {
            try ReceiverSwitch.quickUndo(bases: known, new: new, note: journal.write, next: {
                close()
                while Date() < end, !Task.isCancelled {
                    usleep(5_000)
                    let devices = try scan()
                    guard devices.count == 1, devices[0].usualDongle, tries[devices[0].id, default: 0] < 3 else { continue }
                    // By its code the Xbox 360 program starts to count only when it is configured, but on a Mac it left this
                    // mode 2.4 seconds after the plug-in, and the whole exchange needs about 0.55 seconds.
                    usleep(tries[devices[0].id] == nil ? pause : min(pause, 150_000))
                    tries[devices[0].id, default: 0] += 1
                    journal.write("== USB \(devices[0].revisionLabel)")
                    link = try connect(devices[0], tries.count % 2 == 1, journal.write)
                    return link
                }
                return nil
            }, report: { event in
                journal.write("== \(event)")
                report(event)
            })
            journal.write("== done")
            return nil
        } catch {
            journal.write("== \(error): \(error.localizedDescription)")
            throw error
        }
    }

    /// Every request, without the data it carries, beside the private copy. Written from two threads.
    private final class Journal {
        let url: URL
        private let file: FileHandle, lock = NSLock(), start = Date()

        init(folder: URL, stage: String) throws {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyyMMdd-HHmmss-SSS"
            url = folder.appendingPathComponent("receiver-\(stage)-\(format.string(from: start)).log")
            try Data().write(to: url, options: .withoutOverwriting)
            chmod(url.path, 0o600)
            file = try FileHandle(forWritingTo: url)
        }

        func write(_ line: String) {
            lock.lock()
            defer { lock.unlock() }
            try? file.write(contentsOf: Data((String(format: "%8.1f ms  ", Date().timeIntervalSince(start) * 1000) + line + "\n").utf8))
        }
    }

}

