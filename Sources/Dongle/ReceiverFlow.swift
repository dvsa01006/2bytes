import Foundation

/// What the window shows while the receiver is updated. Each write is followed by a replug and
/// a check of the program that really started.
@MainActor
final class ReceiverFlow: ObservableObject {
    enum Wish {
        case new, old
        /// The firmware an ordinary G7 Pro is sold with, in place of whatever runs beside the owner's program.
        case retail
    }
    enum Phase: Equatable {
        case ready, working(String), waiting(String), unplug, plug, done(String), failed(String, String)
    }
    /// Runs one stage, or a check when the stage is nil, away from the main thread.
    typealias Work = @Sendable (ReceiverSwitch.Stage?, ReceiverImage.Bundled, @escaping @Sendable (ReceiverSwitch.Event) -> Void) throws -> ReceiverSwitch.State?

    @Published private(set) var phase = Phase.ready
    /// Nil while the length of the step is unknown.
    @Published private(set) var progress: Double?
    /// The question on screen before anything is written.
    @Published var asking: Wish?
    private var wish = Wish.new
    private var edition = ReceiverImage.Bundled.wuchang
    /// When the receiver came back in its usual USB mode.
    private var arrived: Date?
    /// `undo` was sent, so the new program must not be running any more.
    private var undone = false
    /// Another program may be running in the first area, so it is turned off before the new one is written.
    private var replacing = false
    /// `move` was sent: the first area is free after the next replug.
    private var moved = false
    /// `add` was sent.
    private var added = false
    /// When the receiver left the usual mode during the last check. The Xbox 360 program does so by itself,
    /// so the window waits for that mode before it calls this a problem.
    private var left: Date?
    /// The USB connection the last step used. A replug always gives another one.
    private var connection: UInt64 = 0
    private var emptySince: Date?
    /// The new program may be incomplete, so unplugging is unsafe until a later step succeeds.
    private(set) var unsure = false
    private let work: Work
    private var job: Task<ReceiverSwitch.State?, Error>?

    init(work: @escaping Work) { self.work = work }

    var busy: Bool {
        switch phase {
        case .working, .waiting: return true
        default: return false
        }
    }

    /// `quick`: the running program may leave this USB mode, or the receiver is not in it now.
    func start(_ wish: Wish, _ edition: ReceiverImage.Bundled = .wuchang, on connection: UInt64?, quick: Bool = false, replacing: Bool = false) {
        guard !busy, phase != .unplug, phase != .plug else { return }
        let back = wish != .new || edition == .wuchang // Not to another Xbox 360 program.
        guard connection != nil || (back && quick) else { return }
        if unsure, connection == nil { // Never lead to a replug now.
            phase = .failed(t("Программа сейчас не видит донгл.", "The app does not see the dongle now."),
                            t("НЕ ВЫНИМАЙТЕ донгл. Выключите геймпад и отключите его от Mac, потом нажмите ту же кнопку ещё раз.", "DO NOT UNPLUG the dongle. Turn the controller off and disconnect it from the Mac, then click the same button again."))
            return
        }
        self.wish = wish; self.edition = wish == .retail ? .factory : edition
        undone = false; added = false; moved = false; left = nil; self.replacing = replacing || wish == .retail
        if let connection {
            if connection != self.connection { unsure = false }
            self.connection = connection
        }
        if back, quick { return run(.quickUndo) }
        run(wish == .new && !replacing ? .add : nil)
    }

    func finish() { if !busy { phase = .ready; left = nil } }

    /// Only the wait for a receiver can be stopped.
    func cancel() { if case .waiting = phase { job?.cancel() } }

    /// Called after every successful USB scan. `empty`: no GameSir device at all. The receiver
    /// also vanishes for a moment when it changes its USB mode, which is not a replug.
    /// `xbox360`: a device in Xbox 360 mode. It cannot be asked anything.
    /// `retail`: a device that reports version 1.5.2, in any mode.
    func refreshed(receiver: UInt64?, xbox360: Bool = false, retail: Bool = false, empty: Bool, at now: Date = Date()) {
        if xbox360 { unsure = false } // The new program runs, and only a replug leads back from it.
        if let since = left {
            if xbox360 { left = nil; phase = .done(Self.xbox360Done) }
            else if case .working = phase, now.timeIntervalSince(since) >= 15 { phase = Self.quiet }
        }
        if !empty { emptySince = nil } else if emptySince == nil { emptySince = now }
        if phase == .unplug, let emptySince, now.timeIntervalSince(emptySince) >= 1.9 { phase = .plug; arrived = nil }
        else if phase == .plug, wish == .retail, added, retail { phase = .done(Self.retailDone) }
        else if phase == .plug, wish == .new, added, edition == .xbox360, !settled(receiver, xbox360, now) { return }
        else if phase == .plug, let receiver, receiver != connection {
            connection = receiver
            run(nil)
        }
    }

    /// The Xbox 360 program is expected to leave the usual USB mode by itself, which proves that
    /// it runs. If the receiver stays for eight seconds, it is checked like any other.
    private func settled(_ receiver: UInt64?, _ xbox360: Bool, _ now: Date) -> Bool {
        if xbox360 { phase = .done(Self.xbox360Done) }
        guard phase == .plug, let receiver, receiver != connection else { arrived = nil; return false }
        arrived = arrived ?? now
        return now.timeIntervalSince(arrived!) >= 8
    }

    private func run(_ stage: ReceiverSwitch.Stage?) {
        if stage == .add { added = true }
        phase = .working(t("Проверяю донгл", "Checking the dongle")); progress = nil
        let work = work, edition = edition
        Task {
            var started = false
            let (events, feed) = AsyncStream.makeStream(of: ReceiverSwitch.Event.self)
            let job = Task.detached { () throws -> ReceiverSwitch.State? in
                defer { feed.finish() }
                return try work(stage, edition) { feed.yield($0) }
            }
            self.job = job
            for await event in events {
                switch event {
                case .step(let text): phase = .working(text); progress = nil
                case .waiting(let text): phase = .waiting(unsure ? t("НЕ ВЫНИМАЙТЕ донгл. Пробую вернуть прошивку.", "DO NOT UNPLUG the dongle. Trying to restore it.") : text); progress = nil
                case .progress(let value): progress = value
                case .willWrite: started = true
                }
            }
            do {
                let state = try await job.value
                unsure = false
                advance(stage, state)
            }
            catch ReceiverSwitch.Failure.missed where job.isCancelled && !unsure { phase = .ready }
            catch ReceiverSwitch.Failure.stopped { undone = true; phase = .unplug }
            // Its only firmware is in the first area. `quickUndo` has no time for the move.
            catch ReceiverSwitch.Failure.single where stage != .quickUndo && !moved && !undone { moved = true; added = false; run(.move) }
            // Something else runs in the first area: see what, then turn it off.
            catch ReceiverUpdate.Failure.unknownProgram where stage == .add && !replacing && !undone { replacing = true; added = false; undone = true; run(.undo) }
            catch ReceiverSwitch.Failure.running where stage == .add && !replacing && !undone { replacing = true; added = false; run(nil) }
            catch where stage == nil && (wish == .old || replacing && !added) && !undone && Self.unfamiliar(error) {
                undone = true // `undo` has its own, narrower conditions.
                run(.undo)
            }
            catch where stage == nil && wish == .new && added && edition == .xbox360 && !(error is ReceiverSwitch.Failure) && !(error is ReceiverUpdate.Failure) {
                left = Date(); progress = nil
                phase = .working(t("Донгл переключается в режим Xbox 360", "The dongle is changing to Xbox 360 mode"))
            }
            catch {
                if error as? ReceiverSwitch.Failure == .unsure { unsure = true }
                phase = .failed(error.localizedDescription, ReceiverSwitch.advice(after: unsure ? ReceiverSwitch.Failure.unsure : error, started: started))
            }
        }
    }

    private static func unfamiliar(_ error: Error) -> Bool {
        if case .otherDevice = error as? ReceiverSwitch.Failure { return true }
        return error as? ReceiverUpdate.Failure == .unknownProgram
    }

    private static var quiet: Phase { .failed(t("Не удалось проверить, запустилась ли новая прошивка.", "Could not check whether the new firmware started."), t("Новая прошивка уже записана и проверена. Проверьте донгл на Xbox. Вернуть прежнюю прошивку можно в разделе Xbox One, Series кнопкой «Настроить донгл».", "The new firmware is written and verified. Try the dongle on the Xbox. To go back, choose Xbox One, Series and click “Set Up the Dongle”.")) }
    private static var fine: String { t("Донгл исправен. Проверьте, что вставили тот же самый, и повторите.", "The dongle is fine. Check that you plugged the same one in, and try again.") }
    private static var xbox360Done: String { t("Готово. Донгл перешёл в режим Xbox 360: новая прошивка работает.", "Done. The dongle is in Xbox 360 mode: the new firmware works.") }
    private static var newDone: String { t("Готово. На донгле работает нужная прошивка.", "Done. The dongle runs the firmware you chose.") }
    private static var retailDone: String { t("Готово. На донгле магазинная прошивка 1.5.2.", "Done. The dongle runs the retail firmware 1.5.2.") }

    private func advance(_ stage: ReceiverSwitch.Stage?, _ state: ReceiverSwitch.State?) {
        switch (stage, state) {
        case (.add, _): phase = .unplug
        case (.undo, _), (.quickUndo, _), (.move, _): undone = true; phase = .unplug
        case (.restore, _): phase = .done(t("Готово. Донгл снова как в копии.", "Done. The dongle is back to its copy."))
        case (nil, let state?):
            switch (wish, state.running) {
            case (.retail, .first): phase = .done(Self.retailDone)
            case (.retail, .second) where state.suits: phase = .done(Self.retailDone)
            case (.new, .second) where state.suits: phase = .done(Self.newDone)
            case (.old, .second) where !state.copied: // Another dongle than the one from the copy.
                wish = .new; edition = .wuchang; replacing = true
                run(nil)
            case (.new, .second) where (replacing || moved) && !added && !state.added: run(.add)
            case (.retail, .second) where !added && !state.added: run(.add)
            case (.new, .first): phase = .done(Self.newDone)
            case (.new, .second) where !state.added, (.retail, .second) where !state.added: phase = .failed(t("На донгле работает прежняя прошивка. Новая не записана.", "The dongle runs its previous firmware. The new one is not written."), Self.fine)
            case (.new, .second), (.retail, .second): phase = .failed(t("Новая прошивка записана, но донгл запустил прежнюю.", "The new firmware is written, but the dongle started the previous one."), Self.fine)
            case (.old, .second) where state.original: phase = .done(t("Готово. Донгл снова как в копии.", "Done. The dongle is back to its copy."))
            case (.old, .second): run(.restore)
            case (.old, .first) where !undone:
                undone = true
                run(.undo)
            case (.old, .first): phase = .failed(t("Донгл всё ещё запускает новую прошивку.", "The dongle still starts the new firmware."), t("Он исправен. Покажите журнал разработчику.", "It is fine. Show the journal to the developer."))
            }
        case (nil, nil): phase = .ready
        }
    }
}
