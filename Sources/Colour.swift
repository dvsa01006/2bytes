import Foundation
import IOKit
import IOKit.hid

/// The numbers a controller and its dongle report over USB. Nexus chooses its picture by them.
struct Numbers: Equatable {
    let controller: UInt16, dongle: UInt16

    /// Pairs from the table of Nexus. Only these are ever written.
    static let known: [String: Numbers] = [
        "White": Numbers(controller: 0x1003, dongle: 0x1004), "Black": Numbers(controller: 0x109B, dongle: 0x109C), "DragonsDogma": Numbers(controller: 0x106A, dongle: 0x106B),
        "Amazon": Numbers(controller: 0x10BA, dongle: 0x10BB), "GradientSilver": Numbers(controller: 0x10E2, dongle: 0x10E3), "Silver": Numbers(controller: 0x10F6, dongle: 0x10F7),
        "Purple": Numbers(controller: 0x10BF, dongle: 0x10C1), "Orange": Numbers(controller: 0x10C2, dongle: 0x10C0), "Aimlabs": Numbers(controller: 0x10DE, dongle: 0x10DF),
        "WuchangFallenFeathers": Numbers(controller: 0x10A7, dongle: 0x10A8)
    ]
    /// The second pair of the white one: read, never written.
    private static let others = [Numbers(controller: 0x10F9, dongle: 0x10FA)]
    static func isController(_ number: UInt16) -> Bool { (known.values + others).contains { $0.controller == number } }
    static func isDongle(_ number: UInt16) -> Bool { (known.values + others).contains { $0.dongle == number } }

    var bytes: [UInt8] { Codec.le(controller) + Codec.le(dongle) }
}

/// One 64-byte packet to a controller in its service mode, and its answer.
protocol ColourLink { func ask(_ packet: [UInt8]) throws -> [UInt8]? }

/// Changes the four bytes of the colour record of a controller, which lies apart from the firmware.
/// The dongle gets its number from the controller when they connect.
enum Colour {
    enum Failure: LocalizedError, Equatable {
        case absent, closed, silent, unknown, unsure
        var errorDescription: String? {
            switch self {
            case .absent: return t("Геймпад в режиме смены цвета не появился.", "The controller did not appear in the colour mode.")
            case .closed: return t("macOS не дала открыть геймпад.", "macOS did not let the app open the controller.")
            case .silent: return t("Геймпад не ответил.", "The controller did not answer.")
            case .unknown: return t("В геймпаде незнакомая запись о цвете.", "The colour record of this controller is unknown.")
            case .unsure: return t("Запись не совпала с нужной.", "The record does not match.")
            }
        }
        var advice: String {
            switch self {
            case .absent: return t("Ничего не изменено. Выключите геймпад, прижмите крестовину вверх-влево и, не отпуская, вставьте кабель.", "Nothing was changed. Turn the controller off, press the D-pad up-left and plug in the cable while holding it.")
            case .closed, .silent: return t("Ничего не изменено. Выньте кабель, выключите геймпад и повторите.", "Nothing was changed. Unplug the cable, turn the controller off and try again.")
            case .unknown: return t("Ничего не изменено: программа меняет только запись, которую знает.", "Nothing was changed: the app changes only a record it knows.")
            case .unsure: return t("Прошивка не затронута. Выключите геймпад и повторите. Прежняя запись есть в журнале.", "The firmware is untouched. Turn the controller off and try again. The previous record is in the journal.")
            }
        }
    }

    static func packet(_ code: UInt8, _ body: [UInt8] = []) -> [UInt8] {
        let used = [0x0F, 0x42, 0x54, code] + body
        return used + [UInt8](repeating: 0, count: 64 - used.count)
    }

    static func read(_ link: ColourLink) throws -> [UInt8] {
        guard let answer = try link.ask(packet(6)), answer.count == 64, Array(answer[..<4]) == [0x10, 0x42, 0x54, 6] else { throw Failure.silent }
        return Array(answer[4...])
    }

    /// Known numbers and the usual name. They may belong to two pairs: an earlier tool changed only the first one. The rest of the record is kept as it is.
    static func familiar(_ record: [UInt8]) -> Bool {
        record.count == 60 && Numbers.isController(UInt16(record[0]) | UInt16(record[1]) << 8) && Numbers.isDongle(UInt16(record[2]) | UInt16(record[3]) << 8)
            && Array(record[4..<18]) == Array("GameSir-G7 Pro".utf8)
    }

    /// False when nothing had to be changed. Writes at most once, then reads the record back.
    static func change(to numbers: Numbers, _ link: ColourLink, note: (String) throws -> Void, willWrite: () -> Void, pause: () -> Void) throws -> Bool {
        let old = try read(link)
        // The old record is on the disk before anything is sent.
        try note("record " + old.map { String(format: "%02X", $0) }.joined(separator: " "))
        guard familiar(old), Numbers.known.values.contains(numbers) else { throw Failure.unknown }
        let new = numbers.bytes + old[4...]
        if new == old { return false }
        willWrite()
        _ = try? link.ask(packet(7, new))
        pause()
        guard let now = try? read(link) else { throw Failure.unsure }
        try? note("now " + now.map { String(format: "%02X", $0) }.joined(separator: " "))
        guard now == new else { throw Failure.unsure }
        return true
    }
}

/// The real controller. Its service mode is a USB mode of its own, so no other device is ever opened.
/// Used from one thread.
final class ColourPad: ColourLink {
    static let product = 0x5437
    private let manager = IOHIDManagerCreate(nil, 0)
    private var device: IOHIDDevice?, answer: [UInt8]?

    init() throws {
        IOHIDManagerSetDeviceMatching(manager, ["VendorID": 0x3537, "ProductID": Self.product] as CFDictionary)
        IOHIDManagerRegisterInputReportCallback(manager, { context, _, _, _, id, bytes, count in
            guard let context, id == 0x10, count >= 4, bytes[1] == 0x42, bytes[2] == 0x54 else { return }
            Unmanaged<ColourPad>.fromOpaque(context).takeUnretainedValue().answer = Array(UnsafeBufferPointer(start: bytes, count: count))
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        guard IOHIDManagerOpen(manager, 0) == kIOReturnSuccess else { throw Colour.Failure.closed }
    }

    func close() {
        IOHIDManagerRegisterInputReportCallback(manager, nil, nil)
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(manager, 0)
    }

    static func wait(_ seconds: Double) { let end = Date() + seconds; while Date() < end { if CFRunLoopRunInMode(.defaultMode, 0.1, false) == .finished { usleep(50_000) } } }

    /// Waits for exactly one controller in the service mode. Nil when stopped.
    func find(for seconds: Double, stopped: () -> Bool) throws -> Bool {
        let end = Date() + seconds
        while Date() < end {
            if stopped() { return false }
            let found = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
            if found.count == 1, let first = found.first { device = first; Self.wait(1); return !stopped() }
            Self.wait(0.2)
        }
        throw Colour.Failure.absent
    }

    func ask(_ packet: [UInt8]) throws -> [UInt8]? {
        guard let device else { throw Colour.Failure.absent }
        answer = nil
        guard IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0x0F, packet, packet.count) == kIOReturnSuccess else { return nil }
        let end = Date() + 2
        while answer == nil, Date() < end { CFRunLoopRunInMode(.defaultMode, 0.05, true) }
        return answer
    }
}

/// What the window shows while the colour is changed.
@MainActor
final class Painter: ObservableObject {
    enum Phase: Equatable { case ready, connect, working, done, failed(String, String) }
    enum Event { case found }
    /// False when stopped before anything was sent.
    typealias Work = @Sendable (Numbers, @escaping @Sendable (Event) -> Void) throws -> Bool

    @Published private(set) var phase = Phase.ready
    private let work: Work
    private var job: Task<Bool, Error>?

    init(work: @escaping Work = Painter.real) { self.work = work }

    var busy: Bool { phase == .connect || phase == .working }

    func start(_ look: String, then done: @escaping @MainActor () -> Void) {
        guard !busy, let numbers = Numbers.known[look] else { return }
        phase = .connect
        let work = work
        let job = Task.detached { try work(numbers) { _ in Task { @MainActor in if self.phase == .connect { self.phase = .working } } } }
        self.job = job
        Task {
            do { if try await job.value { phase = .done; done() } else { phase = .ready } }
            catch { phase = .failed(error.localizedDescription, (error as? Colour.Failure)?.advice ?? t("Выключите геймпад и повторите.", "Turn the controller off and try again.")) }
        }
    }
    /// Only the wait for the controller can be stopped.
    func stop() { if phase == .connect { job?.cancel() } }
    func finish() { if !busy { phase = .ready } }

    nonisolated static let real: Work = { numbers, report in
        let pad = try ColourPad()
        defer { pad.close() }
        guard try pad.find(for: 180, stopped: { Task.isCancelled }) else { return false }
        report(.found)
        let form = DateFormatter(); form.dateFormat = "yyyyMMdd-HHmmss"; form.locale = Locale(identifier: "en_US_POSIX")
        let file = Job.folder.appendingPathComponent("controller-colour-\(form.string(from: Date())).log")
        try FileManager.default.createDirectory(at: Job.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var text = ""
        _ = try Colour.change(to: numbers, pad, note: { line in
            text += line + "\n"; try text.write(to: file, atomically: true, encoding: .utf8); chmod(file.path, 0o600)
        }, willWrite: {}, pause: { ColourPad.wait(2) })
        return true
    }
}
