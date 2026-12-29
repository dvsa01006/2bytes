import AppKit

/// Starts the helper through the administrator prompt of macOS. The password never reaches this app.
enum Job {
    enum Event: Equatable { case step(String), progress(Double), error(String), advice(String), line(Int), nothing, stopped, done }
    enum Failure: LocalizedError {
        case launch(String), download
        var errorDescription: String? {
            switch self {
            case .launch(let text): return text.isEmpty ? t("Не удалось запустить запись.", "Could not start.") : text
            case .download: return t("Файл не скачался или не совпал с проверенным.", "The file was not downloaded or does not match the verified one.")
            }
        }
    }

    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("2bytes")

    // MARK: Reader

    /// The small program that gives access to the flash. It is not part of this app:
    /// it is downloaded on request from the open project it comes from, at a fixed commit.
    static let readerName = "br23loader.bin"
    private static let downloaded = folder.appendingPathComponent(readerName)
    /// A full build carries it.
    static var reader: URL { [ReceiverJob.inside?.appendingPathComponent(readerName)].compactMap { $0 }.first(where: isReader) ?? downloaded }
    private static func isReader(_ file: URL) -> Bool { (try? Data(contentsOf: file)).map { Codec.sha256(Array($0)) == BootSession.readerHash } ?? false }
    static let readerSource = URL(string: "https://raw.githubusercontent.com/kagaimiq/jl-uboot-tool/adb3f18889e88ac512ce0a3c4d8cc3d3cb30696a/data/loaderblobs/usb/br23loader.bin")!
    static let readerProject = URL(string: "https://github.com/kagaimiq/jl-uboot-tool")!

    static var hasReader: Bool { isReader(reader) }

    static func downloadReader() async throws {
        guard let (data, _) = try? await URLSession.shared.data(from: readerSource),
              Codec.sha256(Array(data)) == BootSession.readerHash else { throw Failure.download }
        try prepareFolder()
        try data.write(to: downloaded, options: .atomic)
    }

    private static func prepareFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    static func showFolder() {
        try? prepareFolder()
        NSWorkspace.shared.open(folder)
    }

    // MARK: Helper

    /// The arguments are passed as data, so no path is ever read as shell code.
    private static let script = """
    on run argv
        set commandText to ""
        repeat with part in argv
            set commandText to commandText & quoted form of (part as text) & " "
        end repeat
        with timeout of 3600 seconds
            do shell script commandText with administrator privileges
        end timeout
    end run
    """

    /// Returns false if the password was refused.
    static func run(_ target: Helper.Target, report: @escaping @Sendable (Event) -> Void) async throws -> Bool {
        guard let program = Bundle.main.executablePath else { throw Failure.launch("") }
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled, .suddenTerminationDisabled], reason: "Writing to the controller")
        defer { ProcessInfo.processInfo.endActivity(awake) }
        try prepareFolder()
        for (name, data) in [(Helper.retailFile, ReceiverJob.retailController), (Helper.wuchangFile, ReceiverJob.wuchangController)] {
            let file = folder.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: file)
            try data?.write(to: file, options: .atomic)
        }
        defer { for name in [Helper.retailFile, Helper.wuchangFile] { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) } }
        try? FileManager.default.removeItem(at: stopFile)
        defer { try? FileManager.default.removeItem(at: stopFile) }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX"); format.dateFormat = "yyyyMMdd-HHmmss"
        let journal = folder.appendingPathComponent("journal-\(format.string(from: Date())).log")
        try Data().write(to: journal, options: .withoutOverwriting)
        chmod(journal.path, 0o600)

        let process = Process(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        // Root inside the owner's session: only there can macOS ask about the boot-mode disk.
        process.arguments = ["-e", script, "/bin/launchctl", "asuser", String(getuid()), program]
            + Helper.arguments(target, reader: reader, folder: folder, journal: journal.lastPathComponent)
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()

        let input = try FileHandle(forReadingFrom: journal)
        var rest = Data()
        func forward() {
            rest += (try? input.readToEnd()) ?? Data()
            while let end = rest.firstIndex(of: 10) {
                if let event = event(String(decoding: rest[rest.startIndex..<end], as: UTF8.self)) { report(event) }
                rest = Data(rest[rest.index(after: end)...])
            }
        }
        while process.isRunning {
            forward()
            try? await Task.sleep(for: .milliseconds(200))
        }
        forward()
        // The helper reports its own errors in the journal. An empty journal means that it never ran.
        guard process.terminationStatus != 0, (try? input.offset()) == 0 else { return true }
        let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        if text.contains("-128") { return false }
        throw Failure.launch(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static let stopFile = folder.appendingPathComponent(Helper.stopFile)
    /// Ends the wait for the controller. Later the helper does not look at it.
    static func stop() { try? Data().write(to: stopFile) }

    static func event(_ line: String) -> Event? {
        guard line.hasPrefix("== ") else { return nil }
        let parts = line.dropFirst(3).split(separator: " ", maxSplits: 1).map(String.init), text = parts.count > 1 ? parts[1] : ""
        switch parts.first {
        case "step": return .step(text)
        case "progress": return Double(text).map(Event.progress)
        case "error": return .error(text)
        case "advice": return .advice(text)
        case "line": return Int(text).map(Event.line)
        case "nothing": return .nothing
        case "stopped": return .stopped
        case "done": return .done
        default: return nil
        }
    }
}
