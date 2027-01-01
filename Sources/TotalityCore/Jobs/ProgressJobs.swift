import Foundation
import Observation

/// One long piece of work, such as an upload, a save or an import, as the progress box shows it.
/// It lives in memory only: names are private, so nothing here is written down or logged.
public struct ProgressJob: Identifiable, Sendable {
    public enum State: Equatable, Sendable {
        case running, paused
        /// No signal. It carries on by itself.
        case waiting
        /// Some or all of it didn't go: what happened, and what did get through.
        case failed(title: String, detail: String)
        case finished
        /// Stopped by the person: what had already gone.
        case cancelled(String)
    }

    /// Only real numbers. `unknown` is a step with nothing to count.
    public enum Amount: Equatable, Sendable {
        case unknown
        case items(done: Int, total: Int)
        case bytes(done: Int, total: Int)
        case share(Double)

        public var fraction: Double? {
            switch self {
            case .unknown: nil
            case .items(let done, let total), .bytes(let done, let total):
                total > 0 ? min(1, max(0, Double(done) / Double(total))) : nil
            case .share(let share): min(1, max(0, share))
            }
        }

        /// How many items or bytes have gone, where that's what's counted.
        public var done: Int {
            switch self {
            case .items(let done, _), .bytes(let done, _): done
            case .unknown, .share: 0
            }
        }

        public var words: String? {
            switch self {
            case .unknown: nil
            case .items(let done, let total): total > 0 ? "\(done.formatted()) of \(total.formatted())" : nil
            case .bytes(let done, let total): total > 0 ? "\(Self.size(done)) of \(Self.size(total))" : nil
            case .share(let share): "\(Int(min(1, max(0, share)) * 100))%"
            }
        }

        private static func size(_ bytes: Int) -> String {
            ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        }
    }

    public let id: UUID
    /// What a second report of the same work is known by, so it never shows twice.
    public let key: String?
    public let module: ModuleID
    /// What to open there, such as a chat.
    public var item: String?
    public var name: String
    /// An SF Symbol.
    public var icon: String
    public var destination: String
    /// The named step it's on, when that says more than the numbers.
    public var step: String?
    public var amount: Amount = .unknown
    public var state: State = .running
    /// False only for work iOS carries on with Totality closed.
    public var needsAppOpen = true
    public var opens = true
    /// Whether it has run long enough to be shown.
    public internal(set) var isDue = false
    public internal(set) var timeLeft: String?

    public init(module: ModuleID, name: String, icon: String, destination: String, key: String? = nil,
                item: String? = nil, step: String? = nil, amount: Amount = .unknown) {
        id = UUID()
        self.module = module
        self.name = name
        self.icon = icon
        self.destination = destination
        self.key = key
        self.item = item
        self.step = step
        self.amount = amount
    }

    /// "312 of 596 · about 4 min", and the like.
    public var line: String {
        switch state {
        case .running:
            [step, amount.words, timeLeft].compactMap { $0 }.joined(separator: " · ")
        case .paused: ["Paused", amount.words].compactMap { $0 }.joined(separator: " · ")
        case .waiting: ["Waiting for signal", amount.words].compactMap { $0 }.joined(separator: " · ")
        case .failed(let title, let detail): [title, detail].filter { !$0.isEmpty }.joined(separator: " · ")
        case .finished: destination
        case .cancelled(let sent): sent
        }
    }

    public var isOver: Bool {
        switch state {
        case .finished, .cancelled: true
        default: false
        }
    }
}

/// What the person can do with a job. A missing one isn't offered.
public struct ProgressControls {
    public var pause: (@MainActor () -> Void)?
    public var resume: (@MainActor () -> Void)?
    /// Stops the work and says what had already gone.
    public var cancel: (@MainActor () -> String)?
    /// Runs only what didn't go.
    public var retry: (@MainActor () -> Void)?

    public init(pause: (@MainActor () -> Void)? = nil, resume: (@MainActor () -> Void)? = nil,
                cancel: (@MainActor () -> String)? = nil, retry: (@MainActor () -> Void)? = nil) {
        self.pause = pause
        self.resume = resume
        self.cancel = cancel
        self.retry = retry
    }
}

/// The time left, from a moving average of real progress. Says nothing until the rate holds steady.
public struct TimeLeft: Sendable {
    private var last: (time: TimeInterval, done: Double)?
    private var first: TimeInterval?
    private var rate: Double?
    private var steady = 0

    public init() {}

    /// `done` is a fraction from 0 to 1. Returns the words to show, or nil.
    public mutating func read(done: Double, at time: TimeInterval) -> String? {
        guard let before = last, done >= before.done else {
            self = TimeLeft()
            last = (time, done)
            first = time
            return nil
        }
        // Readings closer than this say more about the clock than the work.
        guard time - before.time >= 0.5 else { return words(done, at: time) }
        let now = (done - before.done) / (time - before.time)
        if let rate {
            let average = rate * 0.7 + now * 0.3
            steady = abs(average - rate) <= rate * 0.25 ? steady + 1 : 0
            self.rate = average
        } else {
            rate = now
        }
        last = (time, done)
        return words(done, at: time)
    }

    private func words(_ done: Double, at time: TimeInterval) -> String? {
        guard steady >= 2, let rate, rate > 0, let first, time - first >= 5 else { return nil }
        let seconds = (1 - done) / rate
        if seconds < 60 { return "almost done" }
        let minutes = Int((seconds / 60).rounded(.up))
        return minutes < 100 ? "about \(minutes) min" : "about \(Int((Double(minutes) / 60).rounded(.up))) hr"
    }
}

/// Every long job reports here, and the progress box draws what it finds.
@MainActor
@Observable
public final class ProgressJobs {
    public static let shared = ProgressJobs()

    /// Something for VoiceOver to say: the start, each quarter, the end and trouble. Nothing in between.
    public struct Spoken: Equatable, Sendable {
        public let number: Int
        public let text: String
    }

    public private(set) var jobs: [ProgressJob] = [] {
        didSet {
            let now = jobs.contains(where: \.isDue)
            if hasShown != now { hasShown = now }
        }
    }
    /// Whether there's a box to draw. It changes far less often than the numbers, so the app's root watches this.
    public private(set) var hasShown = false
    public private(set) var spoken: Spoken?
    @ObservationIgnored private var controls: [UUID: ProgressControls] = [:]
    @ObservationIgnored private var estimates: [UUID: TimeLeft] = [:]
    @ObservationIgnored private var quarters: [UUID: Int] = [:]
    @ObservationIgnored private let showsAfter: Duration
    @ObservationIgnored private let lingers: Duration
    @ObservationIgnored private let clock: @MainActor () -> TimeInterval

    public init(showsAfter: Duration = .seconds(3), lingers: Duration = .seconds(4),
                clock: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.showsAfter = showsAfter
        self.lingers = lingers
        self.clock = clock
    }

    /// Those that have run long enough to show.
    public var shown: [ProgressJob] { jobs.filter(\.isDue) }

    /// The one the box shows: news first, then trouble, then what's moving.
    public var front: ProgressJob? {
        func rank(_ job: ProgressJob) -> Int {
            switch job.state {
            case .finished, .cancelled: 0
            case .failed: 1
            case .running: 2
            case .waiting: 3
            case .paused: 4
            }
        }
        return shown.min { rank($0) < rank($1) }
    }

    public var saysKeepOpen: Bool {
        shown.contains { $0.needsAppOpen && ($0.state == .running || $0.state == .waiting) }
    }

    /// Starts showing a job. One with the same key carries on in its place.
    @discardableResult
    public func start(_ job: ProgressJob, controls: ProgressControls = .init()) -> UUID {
        var job = job
        if let key = job.key, let index = jobs.firstIndex(where: { $0.key == key }) {
            let old = jobs[index]
            job.isDue = old.isDue
            drop(old.id)
            jobs.insert(job, at: min(index, jobs.count))
        } else {
            jobs.append(job)
        }
        self.controls[job.id] = controls
        let id = job.id
        if !job.isDue {
            Task { [weak self, showsAfter] in
                try? await Task.sleep(for: showsAfter)
                self?.due(id)
            }
        }
        return id
    }

    public func id(for key: String) -> UUID? { jobs.first { $0.key == key }?.id }
    public func job(_ id: UUID) -> ProgressJob? { jobs.first { $0.id == id } }
    public func controls(of id: UUID) -> ProgressControls { controls[id] ?? .init() }
    public func replace(_ new: ProgressControls, of id: UUID) {
        if job(id) != nil { controls[id] = new }
    }

    func due(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), !jobs[index].isOver else { return }
        jobs[index].isDue = true
        say("\(jobs[index].name), \(jobs[index].line)")
    }

    public func report(_ id: UUID, _ amount: ProgressJob.Amount, step: String? = nil) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), !jobs[index].isOver else { return }
        var job = jobs[index]
        if job.step != step { estimates[id] = nil }
        job.step = step
        job.amount = amount
        if job.state == .running, let done = amount.fraction {
            var estimate = estimates[id] ?? TimeLeft()
            job.timeLeft = estimate.read(done: done, at: clock())
            estimates[id] = estimate
            let quarter = Int(done * 4)
            if quarter > quarters[id, default: 0], quarter < 4 {
                quarters[id] = quarter
                if job.isDue { say("\(job.name), \(quarter * 25) percent") }
            }
        } else if amount.fraction == nil {
            job.timeLeft = nil
        }
        jobs[index] = job
    }

    public func set(_ id: UUID, _ state: ProgressJob.State) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].state != state else { return }
        // A pause or a lost signal would spoil the average, so it starts again.
        estimates[id] = nil
        jobs[index].timeLeft = nil
        jobs[index].state = state
        switch state {
        case .failed(let title, let detail):
            if jobs[index].isDue { say("\(jobs[index].name). \(title). \(detail)") } else { end(id) }
        case .waiting:
            if jobs[index].isDue { say("\(jobs[index].name), waiting for signal") }
        case .finished, .cancelled:
            guard jobs[index].isDue else { return end(id) }
            say("\(jobs[index].name), \(state == .finished ? "finished" : jobs[index].line)")
            Task { [weak self, lingers] in
                try? await Task.sleep(for: lingers)
                guard self?.job(id)?.isOver == true else { return }
                self?.end(id)
            }
        case .running, .paused: break
        }
    }

    /// Where Open goes, and whether Totality has to stay open, once either is known after the start.
    public func update(_ id: UUID, item: String?, needsAppOpen: Bool = true) {
        guard let index = jobs.firstIndex(where: { $0.id == id }),
              jobs[index].item != item || jobs[index].needsAppOpen != needsAppOpen else { return }
        jobs[index].item = item
        jobs[index].needsAppOpen = needsAppOpen
    }

    public func finish(_ id: UUID) { set(id, .finished) }

    public func pause(_ id: UUID) {
        guard let pause = controls[id]?.pause else { return }
        set(id, .paused)
        pause()
    }

    public func resume(_ id: UUID) {
        guard let resume = controls[id]?.resume else { return }
        set(id, .running)
        resume()
    }

    public func retry(_ id: UUID) {
        guard let retry = controls[id]?.retry else { return }
        set(id, .running)
        retry()
    }

    /// Stops the work, and says what had already gone. One that only failed is just taken away.
    public func cancel(_ id: UUID) {
        guard let job = job(id) else { return }
        if case .failed = job.state { return end(id) }
        guard let cancel = controls[id]?.cancel else { return }
        let sent = cancel()
        guard self.job(id) != nil else { return }
        set(id, .cancelled(sent))
    }

    public func end(_ id: UUID) {
        drop(id)
    }

    /// Signing out: another account never sees these, and late reports from the old work find nothing.
    public func clear() {
        jobs = []
        controls = [:]
        estimates = [:]
        quarters = [:]
        spoken = nil
    }

    private func drop(_ id: UUID) {
        jobs.removeAll { $0.id == id }
        controls[id] = nil
        estimates[id] = nil
        quarters[id] = nil
    }

    private func say(_ text: String) {
        spoken = Spoken(number: (spoken?.number ?? 0) + 1, text: text)
    }

    #if DEBUG
    /// Made-up jobs for `-show home -at progress-…`.
    public func applyDebug(_ route: String) {
        clear()
        func made(_ job: ProgressJob, _ controls: ProgressControls, _ state: ProgressJob.State = .running, _ left: String? = nil) {
            var job = job
            job.isDue = true
            job.state = state
            job.timeLeft = left
            jobs.append(job)
            self.controls[job.id] = controls
        }
        let all = ProgressControls(pause: {}, resume: {}, cancel: { "312 are in. The rest weren’t sent." }, retry: {})
        var trip = ProgressJob(module: .photos, name: "Uintas trip", icon: "folder", destination: "To Trail Crew",
                               amount: .items(done: 312, total: 596))
        switch route {
        case "progress-off": made(trip, all, .waiting)
        case "progress-bad":
            trip.amount = .items(done: 593, total: 596)
            made(trip, all, .failed(title: "3 files didn’t go", detail: "593 are in"))
        case "progress-done": made(trip, all, .finished)
        case "progress-list":
            made(trip, all, .running, "about 4 min")
            made(ProgressJob(module: .messages, name: "Sunrise at the pass", icon: "video", destination: "To Dana",
                             amount: .bytes(done: 84_000_000, total: 210_000_000)),
                 .init(cancel: { "It wasn’t sent." }), .running, "about 1 min")
            made(ProgressJob(module: .hiking, name: "Your hikes, 2026", icon: "figure.hiking", destination: "To a file",
                             step: "Making the file"), .init(cancel: { "" }))
        default: made(trip, all, .running, "about 4 min")
        }
    }
    #endif
}
