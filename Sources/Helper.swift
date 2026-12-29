import Foundation

/// The language of the window. The helper gets it as an argument.
nonisolated(unsafe) var russian = Locale.preferredLanguages.first?.hasPrefix("ru") == true
func t(_ ru: String, _ en: String) -> String { russian ? ru : en }

/// The part that runs with administrator rights: macOS lets only root take the boot-mode device.
/// Lines that start with `==` are read by the window.
enum Helper {
    /// `xbox` and `off`: the mode for a Mac and an iPhone, in the version line the controller has.
    /// `both`: the same mode in 5.4.4, which an Xbox needs. `stock`: 5.4.4 without it. `retail`: 2.4.4.
    enum Target: String { case xbox, off, both, stock, retail }
    /// The window puts the firmware files here for the helper, which checks them again.
    static let retailFile = "retail.ufw", wuchangFile = "wuchang.bin"

    static let argument = "--switch-bluetooth"
    enum Failure: LocalizedError {
        case absent, busy, mismatch, copy, stopped
        var errorDescription: String? {
            switch self {
            case .absent: return t("Геймпад не появился в режиме прошивки.", "The controller did not appear in its boot mode.")
            case .busy: return t("Запись уже идёт в другом окне.", "Another window is already writing.")
            case .mismatch: return t("Два чтения памяти различаются.", "Two reads of the memory differ.")
            case .copy: return t("Не удалось надёжно сохранить копию памяти или журнал.", "The memory copy or the journal could not be saved safely.")
            case .stopped: return t("Остановлено.", "Stopped.")
            }
        }
    }

    /// The window creates this file to end the wait for the controller. It is not looked at later.
    static let stopFile = "stop"

    static func arguments(_ target: Target, reader: URL, folder: URL, journal: String) -> [String] {
        [argument, target.rawValue, russian ? "ru" : "en", reader.path, folder.path, journal]
    }

    /// `arguments` without the first one.
    static func main(_ arguments: [String]) -> Never {
        guard arguments.count == 5, let target = Target(rawValue: arguments[0]), geteuid() == 0 else {
            log("2bytes: this command is started by the window."); exit(EXIT_FAILURE)
        }
        russian = arguments[1] == "ru"
        let folder = URL(fileURLWithPath: arguments[3])
        // From here on everything goes to the journal, which the window reads.
        guard !arguments[4].contains("/"), let journal = try? open(arguments[4], in: folder, O_WRONLY | O_APPEND),
              dup2(journal.fileDescriptor, STDERR_FILENO) >= 0 else { log(Failure.copy.localizedDescription); exit(EXIT_FAILURE) }
        var wrote = false
        do {
            try run(target, reader: URL(fileURLWithPath: arguments[2]), folder: folder) { wrote = true }
            log("== done")
            exit(EXIT_SUCCESS)
        } catch Failure.stopped {
            log("== stopped")
            exit(EXIT_SUCCESS)
        } catch {
            log("== advice " + advice(after: error, wrote: wrote))
            log("== error " + error.localizedDescription)
            exit(EXIT_FAILURE)
        }
    }

    /// Not stored: the language is set after the start.
    static var reset: String { t("Если геймпад тёмный и не включается, 10 секунд подержите скрепкой кнопку Reset в отверстии сзади и нажмите Xbox.",
                         "If the controller stays dark, hold the Reset button in the hole on the back with a paper clip for 10 seconds and press Xbox.") }

    static func advice(after error: Error, wrote: Bool) -> String {
        if case .busy = error as? Failure { return t("Этот запуск ничего не записал. Не отключайте кабель.", "This run wrote nothing. Do not unplug the cable.") }
        switch error as? Writer.Failure {
        case .unsure, .other: return t("Отключите кабель и проверьте, включается ли геймпад. ", "Unplug the cable and check that the controller turns on. ") + reset
            + t(" Больше ничего не записывайте и приложите журнал к сообщению об ошибке.", " Do not write again, and attach the journal to a bug report.")
        case .wide: return t("Запасная прошивка цела. Отключите кабель и проверьте, что геймпад включается. Больше не прошивайте его этой программой. ", "The spare firmware is intact. Unplug the cable and check that the controller turns on. Do not write to it with this app again. ") + reset
        default: break
        }
        return (wrote ? t("В геймпаде осталась целая прошивка. Отключите кабель и проверьте, что он включается. ", "A complete firmware is still in the controller. Unplug the cable and check that it turns on. ")
                : t("Ничего не записано. Отключите кабель. ", "Nothing was written. Unplug the cable. ")) + reset + t(" Потом можно повторить.", " Then you can try again.")
    }

    private static func run(_ target: Target, reader: URL, folder: URL, willWrite: () -> Void) throws {
        let program = Array(try Data(contentsOf: reader))
        guard Codec.sha256(program) == BootSession.readerHash else { throw BootSession.Failure.reader }
        // A missing or changed file only means that the controller itself must hold the firmware.
        func file(_ name: String) -> Data? { try? open(name, in: folder, O_RDONLY).readToEnd() }
        let files = [file(retailFile).flatMap(Firmware.Retail.program), file(wuchangFile).flatMap { Firmware.Wuchang.matches($0) ? Array($0) : nil }].compactMap { $0 }
        // Held until this process ends.
        let lock = Darwin.open("/var/run/2bytes.lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Failure.busy }

        let link = try capture(folder)
        defer { link.close() }
        let session = BootSession(link: link)
        try session.identify()
        try session.start(reader: program)
        try perform(target, session: session, switcher: Switch(files: files), save: { try save($0, in: folder) }, willWrite: willWrite, log: log)
    }

    /// Everything after the connection. Also used by the tests.
    static func perform(_ target: Target, session: BootSession, switcher: Switch, save: ([UInt8]) throws -> Void, willWrite: () -> Void, log: (String) -> Void) throws {
        log("== step read")
        var now = try session.readAll { log("== progress \($0 / 2)") }
        guard try session.readAll(progress: { log("== progress \(0.5 + $0 / 2)") }) == now else { throw Failure.mismatch }
        func line() { if let line = switcher.line(now) { log("== line \(line)") } }
        guard var run = try switcher.next(target, over: now) else { line(); return log("== nothing") }
        try save(now)
        willWrite()
        while true {
            log(run.area == .first ? "== step spare" : "== step switch")
            try Writer(session: session).run(run) {
                log("== progress \($0)")
                if $0 >= 1 { log("== step verify") }
            }
            now = run.target
            guard let more = try switcher.next(target, over: now) else { return line() }
            run = more
        }
    }

    /// Waits for the device and takes it at once: macOS mounts it as a disk, and one of its commands
    /// makes the controller leave the boot mode.
    private static func capture(_ folder: URL) throws -> USBBootLink {
        if USBBootLink.devices().isEmpty {
            log("== step connect")
            let deadline = Date().addingTimeInterval(180)
            while USBBootLink.devices().isEmpty {
                guard Date() < deadline else { throw Failure.absent }
                guard access(folder.appendingPathComponent(stopFile).path, F_OK) != 0 else { throw Failure.stopped }
                usleep(2000)
            }
        }
        log("== step found")
        // Opening sends no flash command, so it may start again.
        for _ in 1..<3 {
            do { return try USBBootLink(trace: log) } catch USBBootLink.Failure.access { throw USBBootLink.Failure.access } catch {
                log("open: \(error.localizedDescription)")
                let deadline = Date().addingTimeInterval(3)
                usleep(200_000)
                while USBBootLink.devices().isEmpty, Date() < deadline { usleep(2000) }
            }
        }
        return try USBBootLink(trace: log)
    }

    /// A full copy of the memory. Never replaces a file.
    static func save(_ image: [UInt8], in folder: URL) throws {
        for number in 1...99 {
            let name = "G7Pro-\(Codec.sha256(image).prefix(12))\(number == 1 ? "" : "-\(number)").bin"
            if let old = try? open(name, in: folder, O_RDONLY) {
                // The same copy from an earlier run, unless that file was damaged.
                if try old.readToEnd() == Data(image) { return }
                continue
            }
            let file = try open(name, in: folder, O_RDWR | O_CREAT | O_EXCL)
            try file.write(contentsOf: Data(image))
            try file.synchronize()
            try file.seek(toOffset: 0)
            guard try file.readToEnd() == Data(image) else { throw Failure.copy }
            return
        }
        throw Failure.copy
    }

    /// Opens a private file in the owner's folder without following links. Root must not be led to
    /// another file, so the owner and mode are set and checked on the open file, never by its path.
    private static func open(_ name: String, in folder: URL, _ flags: Int32) throws -> FileHandle {
        let directory = Darwin.open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard directory >= 0 else { throw Failure.copy }
        defer { close(directory) }
        var owner = stat(), info = stat()
        guard fstat(directory, &owner) == 0, owner.st_uid != 0 else { throw Failure.copy }
        let descriptor = openat(directory, name, flags | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard descriptor >= 0 else { throw Failure.copy }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        if flags & O_CREAT != 0, geteuid() == 0 { guard fchown(descriptor, owner.st_uid, owner.st_gid) == 0 else { throw Failure.copy } }
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == owner.st_uid else { throw Failure.copy }
        return file
    }

    private static func log(_ text: String) { try? FileHandle.standardError.write(contentsOf: Data((text + "\n").utf8)) }
}
