import Foundation

@MainActor
final class Model: ObservableObject {
    enum Phase: Equatable { case ready, password, working(String), done(changed: Bool), failed(String, String) }
    typealias Work = @Sendable (Helper.Target, @escaping @Sendable (Job.Event) -> Void) async throws -> Bool

    @Published private(set) var phase = Phase.ready
    /// Nil while the length of the step is unknown.
    @Published private(set) var progress: Double?
    @Published private(set) var hasReader: Bool
    @Published private(set) var downloading = false
    @Published private(set) var downloadError: String?
    /// The question on screen.
    @Published var asking: Helper.Target?
    /// What was asked for last.
    private(set) var target = Helper.Target.xbox
    /// The version line in the controller after the last run: 5 or 2.
    private(set) var line: Int?
    private let work: Work

    init(hasReader: Bool = Job.hasReader, work: @escaping Work = { try await Job.run($0, report: $1) }) { self.hasReader = hasReader; self.work = work }

    var busy: Bool {
        switch phase { case .password, .working: return true; default: return false }
    }

    func download() {
        guard !downloading else { return }
        downloading = true; downloadError = nil
        Task {
            do { try await Job.downloadReader(); hasReader = true } catch { downloadError = error.localizedDescription }
            downloading = false
        }
    }

    func start(_ target: Helper.Target) {
        guard phase == .ready, hasReader else { return }
        self.target = target
        phase = .password; progress = nil; line = nil
        let work = work
        Task {
            let (events, feed) = AsyncStream.makeStream(of: Job.Event.self)
            let job = Task.detached { () throws -> Bool in
                defer { feed.finish() }
                return try await work(target) { feed.yield($0) }
            }
            var finished = false, nothing = false, stopped = false, wrote = false, error: String?, advice: String?
            for await event in events {
                switch event {
                case .step(let step):
                    phase = .working(step); progress = nil
                    if step == "spare" || step == "switch" { wrote = true }
                case .progress(let value): progress = value
                case .error(let text): error = text
                case .advice(let text): advice = text
                case .line(let found): line = found
                case .nothing: nothing = true
                case .stopped: stopped = true
                case .done: finished = true
                }
            }
            do {
                guard try await job.value else { return phase = .ready }
                if stopped { return phase = .ready }
                if finished, error == nil { return phase = .done(changed: !nothing) }
            } catch let failure { error = error ?? failure.localizedDescription }
            // Without its own last word the helper may have stopped anywhere.
            phase = .failed(error ?? t("Запись остановилась без ответа.", "The helper stopped without an answer."),
                            advice ?? Helper.advice(after: wrote ? Writer.Failure.unsure : CocoaError(.featureUnsupported), wrote: wrote))
        }
    }

    func finish() { if !busy { phase = .ready } }
}
