import TotalityCore

/// What the room is asked just before a database or its form goes public: the level held now, not the one
/// the screen opened with.
@MainActor enum DatabaseRights {
    /// Editors may open a form (docs/publishing-spec.md).
    static func openForm(_ level: (@MainActor @Sendable () async -> Int?)?) async -> String? {
        await RightsCheck.ask(level, atLeast: 50).refusal
    }

    /// The page shows the whole database, so only an admin publishes it.
    static func publishPage(_ level: (@MainActor @Sendable () async -> Int?)?) async -> String? {
        await RightsCheck.ask(level, atLeast: 75).refusal
    }
}
