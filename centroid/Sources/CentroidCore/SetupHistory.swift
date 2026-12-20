import Foundation

/// All revisions of one firearm, in effective order.
public struct SetupHistory: Hashable, Sendable {
    public let firearmID: FirearmID
    public let revisions: [SetupRevision]

    public init(firearmID: FirearmID, revisions: [SetupRevision]) {
        self.firearmID = firearmID
        self.revisions = revisions
            .filter { $0.firearmID == firearmID }
            .sorted { ($0.effectiveAt, $0.createdAt, $0.id) < ($1.effectiveAt, $1.createdAt, $1.id) }
    }

    /// The revision in effect at `time`: the latest one effective at or before it.
    public func revision(at time: Date) -> SetupRevision? {
        revisions.last { $0.effectiveAt <= time }
    }

    /// The next revision that takes effect strictly after `time`.
    public func nextRevision(after time: Date) -> SetupRevision? {
        revisions.first { $0.effectiveAt > time }
    }

    public var latest: SetupRevision? { revisions.last }

    public func revision(_ id: SetupRevisionID) -> SetupRevision? {
        revisions.first { $0.id == id }
    }

    /// Every installation period of this exact combination, the given revision included.
    public func revisions(sharingCombinationWith revision: SetupRevision) -> [SetupRevision] {
        revisions.filter { $0.combinationKey == revision.combinationKey }
    }
}

// MARK: - Difference summary

public struct SetupDifference: Hashable, Sendable {
    public let changed: [String]
    public let added: [String]
    public let removed: [String]
    public let unchanged: [String]

    public var hasChanges: Bool { !(changed.isEmpty && added.isEmpty && removed.isEmpty) }

    /// For example "Grip changed · sights unchanged".
    public var summary: String {
        var parts = changed.map { "\($0) changed" }
            + added.map { "\($0) added" }
            + removed.map { "\($0) removed" }
        if parts.isEmpty { parts.append("no component changes") }
        if !unchanged.isEmpty { parts.append(unchanged.joined(separator: ", ") + " unchanged") }
        let text = parts.joined(separator: " · ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    public init(from old: SetupRevision?, to new: SetupRevision) {
        func tokens(_ r: SetupRevision?) -> [String: [String]] {
            Dictionary(grouping: r?.items ?? [], by: { $0.slot.family })
                .mapValues { $0.map(\.combinationToken).sorted() }
        }
        func fitted(_ items: [String]?) -> Bool {
            (items ?? []).contains { !$0.hasSuffix("=absent") }
        }
        let before = tokens(old)
        let after = tokens(new)
        var changed: [String] = [], added: [String] = [], removed: [String] = [], unchanged: [String] = []
        for family in Set(before.keys).union(after.keys).sorted() {
            let b = before[family], a = after[family]
            if b == a { unchanged.append(family) }
            else if !fitted(b) && fitted(a) { added.append(family) }
            else if fitted(b) && !fitted(a) { removed.append(family) }
            else { changed.append(family) }
        }
        self.changed = changed
        self.added = added
        self.removed = removed
        self.unchanged = unchanged
    }
}

// MARK: - Installation intervals

/// A period during which a tracked accessory was fitted to one firearm, derived from
/// the immutable revisions. Past assignments are therefore never lost.
public struct InstallationInterval: Hashable, Sendable {
    public let accessoryID: AccessoryID
    public let firearmID: FirearmID
    public let start: Date
    /// Nil while still installed.
    public let end: Date?
    public let openedBy: SetupRevisionID
    public let closedBy: SetupRevisionID?

    public func overlaps(start s: Date, end e: Date?) -> Bool {
        let endsAfterStart = end.map { $0 > s } ?? true
        let startsBeforeEnd = e.map { start < $0 } ?? true
        return endsAfterStart && startsBeforeEnd
    }
}

public enum Installations {
    public static func intervals(in history: SetupHistory) -> [InstallationInterval] {
        var open: [AccessoryID: (start: Date, revision: SetupRevisionID)] = [:]
        var result: [InstallationInterval] = []
        for revision in history.revisions {
            let present = revision.accessoryIDs
            for (accessory, period) in open where !present.contains(accessory) {
                result.append(InstallationInterval(accessoryID: accessory, firearmID: history.firearmID, start: period.start, end: revision.effectiveAt, openedBy: period.revision, closedBy: revision.id))
                open[accessory] = nil
            }
            for accessory in present where open[accessory] == nil {
                open[accessory] = (revision.effectiveAt, revision.id)
            }
        }
        for (accessory, period) in open {
            result.append(InstallationInterval(accessoryID: accessory, firearmID: history.firearmID, start: period.start, end: nil, openedBy: period.revision, closedBy: nil))
        }
        return result.sorted { ($0.start, $0.accessoryID) < ($1.start, $1.accessoryID) }
    }

    public static func intervals(for accessory: AccessoryID, in histories: [SetupHistory]) -> [InstallationInterval] {
        histories.flatMap { intervals(in: $0) }.filter { $0.accessoryID == accessory }.sorted { $0.start < $1.start }
    }
}

// MARK: - Planning a setup change

/// Which groups a setup change applies to. The default is from the next group on.
public enum SetupChangeScope: Hashable, Sendable {
    case fromNextGroup
    /// Only this group used the new setup; the active setup is unchanged afterwards.
    case thisGroupOnly(GroupID)
    /// The change also applies to these already-recorded groups, chosen explicitly.
    case selectedPreviousGroups([GroupID])
}

public struct SetupChangeRequest: Sendable {
    public var firearm: Firearm
    public var items: [SetupItem]
    public var name: String
    public var changeNote: String?
    public var scope: SetupChangeScope
    /// When the change happened. For `.fromNextGroup` this is normally now.
    public var effectiveAt: Date
    /// Set once the user has agreed to close conflicting installations elsewhere.
    public var confirmCloseConflicts: Bool
    public var photoMediaID: MediaID?

    public init(firearm: Firearm, items: [SetupItem], name: String, changeNote: String? = nil, scope: SetupChangeScope = .fromNextGroup, effectiveAt: Date, confirmCloseConflicts: Bool = false, photoMediaID: MediaID? = nil) {
        self.firearm = firearm
        self.items = items
        self.name = name
        self.changeNote = changeNote
        self.scope = scope
        self.effectiveAt = effectiveAt
        self.confirmCloseConflicts = confirmCloseConflicts
        self.photoMediaID = photoMediaID
    }
}

/// A group whose equipment reference a plan would change, with both values for the audit trail.
public struct GroupRepin: Hashable, Sendable {
    public let groupID: GroupID
    public let before: SetupReference
    public let after: SetupReference

    public init(groupID: GroupID, before: SetupReference, after: SetupReference) {
        self.groupID = groupID
        self.before = before
        self.after = after
    }
}

public struct SetupChangePlan: Sendable {
    /// Revisions to insert for the firearm being changed, in effective order.
    public let revisions: [SetupRevision]
    /// Revisions that end a tracked accessory's installation on another firearm.
    public let closures: [SetupRevision]
    /// Groups to re-pin. Only ever groups the user selected.
    public let repins: [GroupRepin]
    public let difference: SetupDifference
    /// Groups the plan does not touch but that a backdated change may concern.
    /// They are suggested to the user, never reassigned.
    public let suggestedGroups: [GroupID]
}

public enum SetupPlanningError: Error, Hashable, Sendable {
    /// Accessories fitted to another firearm over the requested period. Ask the user,
    /// then retry with `confirmCloseConflicts`.
    case installationConflict([InstallationInterval])
    /// The overlap lies wholly in the past and cannot be closed by a new revision.
    /// The user must correct one of the histories by hand.
    case historicalConflict([InstallationInterval])
    case unknownGroup(GroupID)
    case groupBelongsToAnotherFirearm(GroupID)
    case emptySelection
}

public enum SetupPlanner {
    /// Works out the revisions and re-pins for a change, or explains what needs the user first.
    ///
    /// `request.items` is the full setup as edited from the one in effect at
    /// `request.effectiveAt`. For `.thisGroupOnly` and `.selectedPreviousGroups`, only the
    /// slots that differ are applied to each chosen group's own revision, so a change
    /// recorded today never rewrites components that were different back then.
    ///
    /// - Parameters:
    ///   - histories: every firearm's history, for accessory conflicts.
    ///   - groups: the firearm's recorded groups.
    public static func plan(
        _ request: SetupChangeRequest,
        histories: [SetupHistory],
        groups: [ShotGroup],
        now: Date = Date()
    ) throws -> SetupChangePlan {
        let firearmID = request.firearm.id
        let label = request.firearm.displayName
        let history = histories.first { $0.firearmID == firearmID } ?? SetupHistory(firearmID: firearmID, revisions: [])
        let byID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        let current = history.revision(at: request.effectiveAt)
        let replacedSlots = changedSlots(from: current?.items ?? [], to: request.items)

        var stamp = now
        func nextStamp() -> Date { defer { stamp = stamp.addingTimeInterval(0.001) }; return stamp }
        func patched(_ base: SetupRevision?) -> [SetupItem] {
            (base?.items ?? []).filter { !replacedSlots.contains($0.slot) }
                + request.items.filter { replacedSlots.contains($0.slot) }
        }
        func base(of group: ShotGroup) -> SetupRevision? {
            group.setup.revisionID.flatMap(history.revision) ?? history.revision(at: group.startedAt)
        }

        var revisions: [SetupRevision] = []
        var repins: [GroupRepin] = []
        var selectedIDs: Set<GroupID> = []

        func select(_ ids: [GroupID]) throws -> [ShotGroup] {
            guard !ids.isEmpty else { throw SetupPlanningError.emptySelection }
            return try ids.map { id in
                guard let g = byID[id] else { throw SetupPlanningError.unknownGroup(id) }
                guard g.firearmID == firearmID else { throw SetupPlanningError.groupBelongsToAnotherFirearm(id) }
                return g
            }
        }

        // Derived revisions for chosen groups, one per revision they were pinned to.
        func derive(for chosen: [ShotGroup]) {
            let byBase = Dictionary(grouping: chosen) { base(of: $0)?.id }
            for (_, members) in byBase.sorted(by: { $0.value.map(\.startedAt).min()! < $1.value.map(\.startedAt).min()! }) {
                let b = base(of: members[0])
                let derived = SetupRevision(
                    firearmID: firearmID, parentID: b?.id, firearmLabel: label, name: request.name,
                    changeNote: request.changeNote, effectiveAt: members.map(\.startedAt).min()!,
                    createdAt: nextStamp(), items: patched(b), photoMediaID: request.photoMediaID
                )
                revisions.append(derived)
                for g in members.sorted(by: { $0.startedAt < $1.startedAt }) where g.setup != .revision(derived.id) {
                    repins.append(GroupRepin(groupID: g.id, before: g.setup, after: .revision(derived.id)))
                    selectedIDs.insert(g.id)
                }
            }
        }

        switch request.scope {
        case .fromNextGroup:
            revisions.append(SetupRevision(
                firearmID: firearmID, parentID: current?.id, firearmLabel: label, name: request.name,
                changeNote: request.changeNote, effectiveAt: request.effectiveAt, createdAt: nextStamp(),
                items: request.items, photoMediaID: request.photoMediaID
            ))

        case .thisGroupOnly(let id):
            let group = try select([id])[0]
            derive(for: [group])
            // Put the earlier components back straight after this group, unless the
            // history already records what came next.
            let restoreAt = group.startedAt.addingTimeInterval(1)
            let following = history.nextRevision(after: group.startedAt)
            let laterGroups = groups.filter { $0.firearmID == firearmID && $0.startedAt > group.startedAt && $0.startedAt < restoreAt }
            if let b = base(of: group), following.map({ $0.effectiveAt > restoreAt }) ?? true, laterGroups.isEmpty {
                revisions.append(SetupRevision(
                    firearmID: firearmID, parentID: revisions[0].id, firearmLabel: label, name: b.name,
                    changeNote: "Restored after one group", effectiveAt: restoreAt, createdAt: nextStamp(),
                    items: b.items, photoMediaID: b.photoMediaID
                ))
            }

        case .selectedPreviousGroups(let ids):
            derive(for: try select(ids))
            // The change also holds from the next group on.
            revisions.append(SetupRevision(
                firearmID: firearmID, parentID: current?.id, firearmLabel: label, name: request.name,
                changeNote: request.changeNote, effectiveAt: request.effectiveAt, createdAt: nextStamp(),
                items: request.items, photoMediaID: request.photoMediaID
            ))
        }

        // Tracked accessories can only be on one firearm at a time.
        let merged = SetupHistory(firearmID: firearmID, revisions: history.revisions + revisions)
        let newIDs = Set(revisions.map(\.id))
        let periods = Installations.intervals(in: merged).filter { interval in
            // Periods that a new revision opens, or that a new revision lies inside.
            newIDs.contains(interval.openedBy)
                || revisions.contains { r in r.accessoryIDs.contains(interval.accessoryID) && r.effectiveAt >= interval.start && interval.end.map { r.effectiveAt < $0 } ?? true }
        }
        let others = histories.filter { $0.firearmID != firearmID }
        var conflicts: [InstallationInterval] = []
        var conflictStart: [InstallationInterval: Date] = [:]
        for period in periods {
            for other in Installations.intervals(for: period.accessoryID, in: others) where other.overlaps(start: period.start, end: period.end) {
                if !conflicts.contains(other) { conflicts.append(other) }
                conflictStart[other] = min(conflictStart[other] ?? period.start, period.start)
            }
        }
        var closures: [SetupRevision] = []
        if !conflicts.isEmpty {
            let historical = conflicts.filter { $0.end != nil || $0.start >= conflictStart[$0]! }
            if !historical.isEmpty { throw SetupPlanningError.historicalConflict(historical) }
            guard request.confirmCloseConflicts else { throw SetupPlanningError.installationConflict(conflicts) }
            for (firearm, intervals) in Dictionary(grouping: conflicts, by: \.firearmID).sorted(by: { $0.key < $1.key }) {
                let other = others.first { $0.firearmID == firearm }!
                let at = intervals.map { conflictStart[$0]! }.min()!
                let fitted = other.revision(at: at)!
                let moved = Set(intervals.map(\.accessoryID))
                let items = fitted.items.map { item -> SetupItem in
                    guard let a = item.accessoryID, moved.contains(a) else { return item }
                    return SetupItem(slot: item.slot, state: .absent, label: "Moved to \(label)")
                }
                closures.append(SetupRevision(
                    firearmID: firearm, parentID: fitted.id, firearmLabel: fitted.firearmLabel,
                    name: fitted.name, changeNote: "Accessory moved to \(label)",
                    effectiveAt: at, createdAt: nextStamp(), items: items
                ))
            }
        }

        // A change dated in the past can concern groups still pinned to the revision it
        // follows. They are offered to the user, never reassigned.
        var suggested: [GroupID] = []
        let firearmGroups = groups.filter { $0.firearmID == firearmID && !selectedIDs.contains($0.id) }
        for revision in revisions where revision.effectiveAt < now {
            let next = merged.revisions.first { $0.effectiveAt > revision.effectiveAt && !newIDs.contains($0.id) }?.effectiveAt
            suggested += suggestions(forRevisionEffectiveAt: revision.effectiveAt, until: next, previous: revision.parentID, groups: firearmGroups)
        }
        if case .thisGroupOnly = request.scope { suggested = [] }

        return SetupChangePlan(
            revisions: revisions.sorted { ($0.effectiveAt, $0.createdAt) < ($1.effectiveAt, $1.createdAt) },
            closures: closures,
            repins: repins,
            difference: SetupDifference(from: current, to: SetupRevision(firearmID: firearmID, parentID: nil, firearmLabel: label, name: request.name, effectiveAt: request.effectiveAt, items: request.items)),
            suggestedGroups: suggested.reduce(into: [GroupID]()) { if !$0.contains($1) { $0.append($1) } }
        )
    }

    static func changedSlots(from old: [SetupItem], to new: [SetupItem]) -> Set<Slot> {
        let before = Dictionary(grouping: old, by: \.slot).mapValues { $0.map(\.combinationToken).sorted() }
        let after = Dictionary(grouping: new, by: \.slot).mapValues { $0.map(\.combinationToken).sorted() }
        let changedTokens = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
        // A relabelled or re-noted item in an otherwise unchanged slot is still carried over.
        let changedDetails = Set(after.keys).filter { slot in
            before[slot] == after[slot] && old.filter { $0.slot == slot } != new.filter { $0.slot == slot }
        }
        return changedTokens.union(changedDetails)
    }

    /// Groups shot after a backdated revision took effect that are still pinned to the
    /// revision it follows. Offered for review; the caller must never re-pin them silently.
    public static func suggestions(forRevisionEffectiveAt start: Date, until end: Date?, previous: SetupRevisionID?, groups: [ShotGroup]) -> [GroupID] {
        groups.filter { g in
            g.startedAt >= start && (end.map { g.startedAt < $0 } ?? true)
                && (previous.map { g.setup == .revision($0) } ?? (g.setup == .unknown))
        }
        .sorted { $0.startedAt < $1.startedAt }
        .map(\.id)
    }
}

// MARK: - Older imports

public enum SetupProposal: Hashable, Sendable {
    /// The revision in effect at the capture time. Shown to the user for confirmation.
    case proposed(SetupRevisionID)
    case unknown(UnknownSetupReason)
}

public enum UnknownSetupReason: String, Hashable, Sendable {
    case missingTime, conflictingTimes, beforeFirstRevision
}

public enum ImportProposal {
    /// Proposes the setup for an imported photo from every capture time available for it
    /// (embedded metadata, file dates, the user's entry). Times that disagree across a
    /// setup change leave the setup unknown.
    public static func setup(captureTimes: [Date], history: SetupHistory) -> SetupProposal {
        guard !captureTimes.isEmpty else { return .unknown(.missingTime) }
        let revisions = Set(captureTimes.map { history.revision(at: $0)?.id })
        guard revisions.count == 1, let only = revisions.first else { return .unknown(.conflictingTimes) }
        guard let id = only else { return .unknown(.beforeFirstRevision) }
        return .proposed(id)
    }
}
