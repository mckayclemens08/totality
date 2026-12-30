import Foundation

/// The same controls drive the live audio session and the isolated screenshot preview.
public struct CallPresentation: Equatable, Sendable {
    public enum Action: Equatable, Sendable { case decline, accept, mute, speaker, hold, end }
    public enum Stage: Equatable, Sendable {
        case ringing, waiting(String), active(Date)
    }

    public let name: String
    public private(set) var stage: Stage
    public private(set) var muted: Bool
    public private(set) var speaker: Bool
    public private(set) var held: Bool
    private let canHold: Bool
    private var previewTime: Date?

    public init(name: String, stage: Stage, muted: Bool = false, speaker: Bool = false,
                held: Bool = false, canHold: Bool = false) {
        self.name = name
        self.stage = stage
        self.muted = muted
        self.speaker = speaker
        self.held = held
        self.canHold = canHold
    }

    public var actions: [Action] {
        switch stage {
        case .ringing: [.decline, .accept]
        case .waiting: [.end]
        case .active: canHold || held ? [.mute, .speaker, .hold, .end] : [.mute, .speaker, .end]
        }
    }

    public func status(at date: Date) -> String {
        switch stage {
        case .ringing: return "Totality Audio"
        case .waiting(let text): return text
        case .active(let start):
            let seconds = max(0, Int((previewTime ?? date).timeIntervalSince(start)))
            return String(format: "%@ · %d:%02d", held ? "On hold" : "Connected", seconds / 60, seconds % 60)
        }
    }

    #if DEBUG
    public static func sample(page: String?, name: String, now: Date) -> Self? {
        switch page {
        case "ringing": return Self(name: name, stage: .ringing, canHold: true)
        case "call":
            var sample = Self(name: name, stage: .active(now.addingTimeInterval(-48)), canHold: true)
            sample.previewTime = now
            return sample
        default: return nil
        }
    }

    /// No service, audio session, settings store or call identifier is attached to a preview.
    public func previewAfter(_ action: Action, now: Date) -> Self? {
        guard actions.contains(action) else { return self }
        var copy = self
        switch action {
        case .accept: copy.stage = .active(now)
        case .decline, .end: return nil
        case .mute: copy.muted.toggle()
        case .speaker: copy.speaker.toggle()
        case .hold: copy.held.toggle()
        }
        return copy
    }
    #endif
}

public enum CallsListState: Equatable, Sendable {
    case history, people, disconnected, empty, loading, failed

    public enum Destination: Equatable, Sendable { case preview, dial, unavailable }

    public static func destination(hasChat: Bool, sample: Bool, ready: Bool, busy: Bool) -> Destination {
        guard hasChat else { return .unavailable }
        if sample { return .preview }
        return ready && !busy ? .dial : .unavailable
    }

    #if DEBUG
    public static func fixture(_ value: String?) -> Self? {
        switch value {
        case "empty": .empty
        case "loading": .loading
        case "failed": .failed
        default: nil
        }
    }
    #endif

    public static func resolve(history: Bool, ready: Bool, people: Bool,
                               override: Self? = nil, retried: Bool = false) -> Self {
        if let override { return override == .failed && retried ? .empty : override }
        if history { return .history }
        if !ready { return .disconnected }
        return people ? .people : .empty
    }
}

/// Route only the buttons available for the displayed call. A delayed tap must
/// never accept or end a replacement call.
@MainActor
public protocol CallControlTarget: AnyObject {
    var displayedCallID: UUID? { get }
    func answer() async
    func hangUp() async
    func toggleMute()
    func toggleSpeaker()
    func toggleHold()
}

extension CallPresentation {
    @MainActor
    public func perform(_ action: Action, for id: UUID, on target: any CallControlTarget) async {
        guard target.displayedCallID == id, actions.contains(action) else { return }
        switch action {
        case .accept: await target.answer()
        case .decline, .end: await target.hangUp()
        case .mute: target.toggleMute()
        case .speaker: target.toggleSpeaker()
        case .hold: target.toggleHold()
        }
    }
}
