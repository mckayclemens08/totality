/// The words, links and pictures Home keeps for its next first frame. A module that has been read replaces its own;
/// one that hasn't keeps what was saved.
public struct HomeSnapshotLines: Equatable, Sendable {
    public private(set) var lines: [String: [String]]
    public private(set) var references: [String: ContentRef]
    public private(set) var targets: [String: [NotificationTarget?]]
    public private(set) var heroes: [String: GlanceHero]

    public init(
        lines: [String: [String]] = [:], references: [String: ContentRef] = [:],
        targets: [String: [NotificationTarget?]] = [:], heroes: [String: GlanceHero] = [:]
    ) {
        self.lines = lines
        self.references = references
        self.targets = targets
        self.heroes = heroes
    }

    /// `glance` is what a module that has finished reading shows. A quiet one has nothing worth keeping.
    public mutating func read(_ glance: ModuleGlance?, for module: ModuleID, owner: String?) {
        let key = module.rawValue
        (lines[key], references[key], targets[key], heroes[key]) = (nil, nil, nil, nil)
        guard let glance, !glance.isQuiet, !glance.lines.isEmpty else { return }
        lines[key] = Array(glance.lines.prefix(4))
        references[key] = glance.reference
        if !glance.lineTargets.isEmpty { targets[key] = glance.lineTargets.prefix(4).map { $0?.owned(by: owner) } }
        heroes[key] = glance.hero
    }
}
