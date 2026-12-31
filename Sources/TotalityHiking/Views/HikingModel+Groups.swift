import Foundation
import TotalityCore

/// Group boards and totals (GAP-39). Nothing about a person's hiking reaches a group until they turn it on for it.
extension HikingModel {
    static let groupChoicesKey = "hiking.groupTotals"
    public static let feetPerMetre = 3.280839895
    public static let metresPerMile = 1609.344

    /// The groups this person turned sharing on for, and who was in each when the record was last posted.
    var groupChoices: [String: [String]] {
        get {
            guard let rankedDefaults else { return keptGroupChoices }
            return rankedDefaults.dictionary(forKey: Self.groupChoicesKey) as? [String: [String]] ?? [:]
        }
        set {
            keptGroupChoices = newValue
            rankedDefaults?.set(newValue, forKey: Self.groupChoicesKey)
        }
    }

    /// This phone's record for a group, from this season's hikes only.
    func ownHikingRecord() -> HikingRecord {
        let season = Season.current(now())
        let these = hikes.filter { Season.current($0.endedAt) == season }
        let miles = these.reduce(0) { $0 + $1.metres } / Self.metresPerMile
        let feet = these.reduce(0) { $0 + $1.climb } * Self.feetPerMetre
        return HikingRecord(onBoard: ranked?.enabled == true, season: season,
                            miles: min(HikingRecord.mostMiles, max(0, (miles * 10).rounded() / 10)),
                            feet: min(HikingRecord.mostFeet, max(0, feet.rounded())))
    }

    public func sharesTotals(with group: HikingGroup) -> Bool {
        groupChoices[group.room] != nil || group.records[group.me]?.isEmpty == false
    }

    /// Reads the groups, and posts again wherever what a group has from this phone is out of date.
    public func loadHikingGroups() async {
        await inGroupOrder { await self.refreshHikingGroups() }
    }

    /// Turns sharing with one group on or off. False when the group couldn't be told, and then nothing changes.
    @discardableResult
    public func setSharesTotals(_ on: Bool, with room: String) async -> Bool {
        var done = false
        await inGroupOrder {
            guard let groupHiking = self.groupHiking, let group = self.hikingGroups.first(where: { $0.room == room }),
                  !on || self.phase == .ready else { return }
            do {
                try await groupHiking.postHikingRecord(on ? self.ownHikingRecord() : .empty, to: room)
                self.groupChoices[room] = on ? group.people.sorted() : nil
                done = true
            } catch {
                return
            }
            if let read = await groupHiking.hikingGroups() { self.hikingGroups = read }
        }
        if !done { notice = "The group couldn't be told. Try again." }
        return done
    }

    /// Called when hikes or the board switch change. Does nothing for someone who shares with no group.
    func groupFiguresChanged() {
        guard groupHiking != nil, !groupChoices.isEmpty else { return }
        Task { await loadHikingGroups() }
    }

    /// One at a time, so a record worked out before sharing was turned off can't go out after it.
    private func inGroupOrder(_ work: @escaping @MainActor () async -> Void) async {
        let earlier = groupTurn
        let turn = Task { @MainActor in
            await earlier?.value
            await work()
        }
        groupTurn = turn
        await turn.value
    }

    private func refreshHikingGroups() async {
        guard let groupHiking, let read = await groupHiking.hikingGroups() else { return }
        hikingGroups = read
        // Without the hikes read, the figures would be wrong.
        guard phase == .ready else { return }
        var choices = groupChoices
        var posted = false
        for room in choices.keys.sorted() {
            // A group that's gone from the list was left, so it's off.
            guard let group = read.first(where: { $0.room == room }) else {
                choices[room] = nil
                continue
            }
            let theirs = group.records[group.me]
            // An empty record there means it was turned off, on another iPhone or by leaving.
            if theirs?.isEmpty == true {
                choices[room] = nil
                continue
            }
            let mine = ownHikingRecord()
            // Someone who joined since can't open the old record, so it's posted again for them.
            guard theirs != mine || !group.people.isSubset(of: choices[room] ?? []) else { continue }
            guard (try? await groupHiking.postHikingRecord(mine, to: room)) != nil else { continue }
            choices[room] = group.people.sorted()
            posted = true
        }
        groupChoices = choices
        if posted, let after = await groupHiking.hikingGroups() { hikingGroups = after }
    }

    /// Groups where someone shares, which get a pill on the boards.
    public var sharingGroups: [HikingGroup] {
        hikingGroups.filter { $0.records.values.contains { !$0.isEmpty } }
    }

    /// The people in a group who are on its board.
    public func onBoard(in room: String) -> Set<String> {
        Set((hikingGroups.first { $0.room == room }?.records ?? [:]).filter { $0.value.onBoard }.keys)
    }

    /// This season's miles and feet shared with a group, or nil when nobody has shared any.
    public func totals(of group: HikingGroup) -> (miles: Double, feet: Double)? {
        let season = Season.current(now())
        let these = group.records.values.filter { $0.season == season && $0.isPossible }
        guard !these.isEmpty else { return nil }
        return (these.reduce(0) { $0 + $1.miles }, these.reduce(0) { $0 + $1.feet })
    }
}
