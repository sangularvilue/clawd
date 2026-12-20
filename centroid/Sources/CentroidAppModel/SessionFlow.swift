import Foundation
import Observation

/// What the next group starts from. Each value shows as an editable chip; one tap accepts all.
public struct CaptureDefaults: Hashable, Codable, Sendable {
    public var firearmID: FirearmID?
    public var distance: ShootingDistance?
    public var ammunition: String?
    public var expectedShots: Int?
    /// Slow, timed or rapid fire, or the shooter's own label.
    public var fireType: FireType?
    /// Seconds allowed for the string, when the course of fire has a limit. Zero or less means none.
    public var timeLimit: TimeInterval? {
        didSet { if let t = timeLimit, !(t > 0 && t.isFinite) { timeLimit = nil } }
    }

    public init(firearmID: FirearmID? = nil, distance: ShootingDistance? = nil, ammunition: String? = nil, expectedShots: Int? = nil,
                fireType: FireType? = nil, timeLimit: TimeInterval? = nil) {
        self.firearmID = firearmID
        self.distance = distance
        self.ammunition = ammunition
        self.expectedShots = expectedShots
        self.fireType = fireType
        self.timeLimit = timeLimit.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
    }
}

public struct Chip: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable, Identifiable {
        case firearm, setup, distance, fire, ammunition, shots, location
        public var id: String { rawValue }
    }
    public let kind: Kind
    public let title: String
    public let value: String
    public let isSet: Bool
    public var id: Kind { kind }
}

/// The result of a capture: the original is on disk and in the database.
public struct SavedCapture: Hashable, Sendable {
    public let capture: Capture
    public let group: ShotGroup
    /// "Saved · safe to close": shown at once, before any review.
    public let confirmation: String
}

/// One firearm's rounds at session close.
public struct SessionFirearmSummary: Identifiable, Sendable {
    public let firearm: Firearm
    public let groups: [ShotGroup]
    /// Groups with no round count yet.
    public let groupsWithoutRounds: [ShotGroup]
    public let recorded: RoundCount
    public var id: FirearmID { firearm.id }
}

public struct SessionCloseSummary: Sendable {
    public let firearms: [SessionFirearmSummary]
    public let unassignedGroups: [ShotGroup]
    /// Photos still waiting for review. Closing never requires resolving them.
    public let unresolvedCaptures: [Capture]
}

/// A capture session from start to close, as in spec §01.
@MainActor
@Observable
public final class SessionFlow {
    public let app: AppModel
    public private(set) var session: Session?
    public var defaults: CaptureDefaults
    /// A location chosen before the session starts. Blank unless the user picks one.
    public var pendingVenue: String?
    public private(set) var groups: [ShotGroup] = []
    public private(set) var captures: [Capture] = []
    /// The most recent save, for the immediate "safe to dismiss" feedback.
    public private(set) var lastSaved: SavedCapture?

    public init(app: AppModel) {
        self.app = app
        let suggested = app.read { try $0.suggestedDefaults() } ?? nil
        defaults = CaptureDefaults(firearmID: suggested?.firearmID, distance: suggested?.distance, ammunition: suggested?.ammunition,
                                   fireType: suggested?.fireType, timeLimit: suggested?.timeLimit)
        if let open = app.openSession { resume(open) }
    }

    public func resume(_ s: Session) {
        session = s
        refresh()
        if let last = groups.last {
            // Keep the current setup, distance and course of fire for the next group.
            defaults.firearmID = last.firearmID ?? defaults.firearmID
            defaults.distance = last.distance ?? defaults.distance
            defaults.ammunition = last.ammunition ?? defaults.ammunition
            defaults.expectedShots = last.expectedShots ?? defaults.expectedShots
            if last.fireType != nil || last.timeLimit != nil {
                defaults.fireType = last.fireType
                defaults.timeLimit = last.timeLimit
            }
        }
    }

    public func refresh() {
        guard let s = session else { groups = []; captures = []; return }
        groups = app.read { try $0.groups(session: s.id) } ?? []
        captures = app.read { try $0.captures(session: s.id) } ?? []
        if let fresh = app.read({ try $0.session(s.id) }) { session = fresh }
    }

    /// The setup new groups will pin: the active revision of the default firearm.
    public var activeSetup: SetupRevision? {
        guard let f = defaults.firearmID else { return nil }
        return app.read { try $0.activeRevision(for: f, at: app.now) } ?? nil
    }

    public var chips: [Chip] {
        let firearm = app.firearm(defaults.firearmID)
        let setup = activeSetup
        return [
            Chip(kind: .firearm, title: "Firearm", value: firearm?.displayName ?? "Unassigned", isSet: firearm != nil),
            Chip(kind: .setup, title: "Setup", value: setup?.name ?? (firearm == nil ? "—" : "Not recorded"), isSet: setup != nil),
            Chip(kind: .distance, title: "Distance", value: Format.distance(defaults.distance), isSet: defaults.distance != nil),
            Chip(kind: .fire, title: "Fire", value: Format.fire(defaults.fireType, limit: defaults.timeLimit) ?? "Not set",
                 isSet: defaults.fireType != nil || defaults.timeLimit != nil),
            Chip(kind: .ammunition, title: "Ammunition", value: defaults.ammunition ?? "Not set", isSet: defaults.ammunition != nil),
            Chip(kind: .shots, title: "Shots", value: defaults.expectedShots.map(String.init) ?? "Not set", isSet: defaults.expectedShots != nil),
            Chip(kind: .location, title: "Location", value: (session == nil ? pendingVenue : session?.venue) ?? "None",
                 isSet: (session == nil ? pendingVenue : session?.venue) != nil),
        ]
    }

    /// Starts a session with the current defaults. Location stays blank unless chosen.
    @discardableResult
    public func start(venue: String? = nil, kind: SessionKind = .practice) -> Session? {
        let now = app.now
        let s = Session(startedAt: now, timeZoneID: TimeZone.current.identifier, venue: (venue ?? pendingVenue).nilIfBlank, kind: kind, createdAt: now)
        guard let started = app.perform({ try $0.startSession(s) }) else { return nil }
        session = started
        pendingVenue = nil
        refresh()
        return started
    }

    public func setVenue(_ venue: String?) {
        guard var s = session else { return }
        s.venue = venue?.nilIfBlank
        app.perform { try $0.updateSession(s) }
        refresh()
    }

    /// Saves a photo as a new group with the current defaults. The original is written
    /// first, so the result is safe to dismiss as soon as this returns.
    @discardableResult
    public func capture(_ data: Data, source: CaptureSource, capturedAt: Date?) -> SavedCapture? {
        if session == nil { start() }
        guard let s = session else { return nil }
        let time = capturedAt ?? app.now
        let d = defaults
        let result: (ShotGroup, Capture)? = app.perform { store in
            let g = try store.recordGroup(session: s.id, firearm: d.firearmID, distance: d.distance, ammunition: d.ammunition?.nilIfBlank,
                                          expectedShots: d.expectedShots, fireType: d.fireType, timeLimit: d.timeLimit, startedAt: time)
            let c = try store.ingestPhoto(data, source: source, capturedAt: capturedAt, session: s.id, groups: [g.id])
            return (try store.group(g.id) ?? g, c)
        }
        guard let (group, capture) = result else { return nil }
        let note = capture.duplicateOf != nil ? "Saved · this photo matches an earlier one" : "Saved · safe to close"
        lastSaved = SavedCapture(capture: capture, group: group, confirmation: note)
        refresh()
        return lastSaved
    }

    /// Adds another group from a photo already saved, such as a second bull on the sheet.
    @discardableResult
    public func addGroup(from capture: Capture) -> ShotGroup? {
        guard let s = session ?? capture.sessionID.flatMap({ id in app.read { try $0.session(id) } ?? nil }) else { return nil }
        let d = defaults
        let g: ShotGroup? = app.perform { store in
            let g = try store.recordGroup(session: s.id, firearm: d.firearmID, distance: d.distance, ammunition: d.ammunition?.nilIfBlank,
                                          expectedShots: d.expectedShots, fireType: d.fireType, timeLimit: d.timeLimit,
                                          startedAt: capture.capturedAt ?? capture.importedAt)
            try store.linkCapture(capture.id, to: g.id)
            return g
        }
        refresh()
        return g
    }

    public func saveForLater(_ capture: Capture) {
        app.perform { store in
            try store.setReview(capture.id, .deferred)
            for g in try store.groups(capture: capture.id) where g.status != .reviewed {
                try store.setGroupStatus(g.id, .deferred)
            }
        }
        refresh()
    }

    // MARK: Setup changes

    /// A draft of the active setup for editing.
    public func setupDraft() -> SetupDraft? {
        guard let f = app.firearm(defaults.firearmID) else { return nil }
        return SetupDraft(firearm: f, revision: activeSetup)
    }

    /// Previews a change without saving it. A change defaults to "From next group".
    public func preview(_ draft: SetupDraft, scope: SetupChangeScope, confirmMove: Bool = false) -> Result<SetupChangePlan, StoreError> {
        app.planSetupChange(draft, scope: scope, confirmMove: confirmMove)
    }

    /// Groups of this session the change could also apply to, for "Selected previous groups".
    public func previousGroups(for firearm: FirearmID) -> [ShotGroup] {
        groups.filter { $0.firearmID == firearm }
    }

    @discardableResult
    public func apply(_ plan: SetupChangePlan) -> Bool {
        let ok = app.perform { try $0.apply(plan) } != nil
        refresh()
        return ok
    }

    // MARK: Closing

    public func closeSummary() -> SessionCloseSummary? {
        guard let s = session else { return nil }
        let usage = app.read { try $0.usage(session: s.id) } ?? []
        let withRounds = Set(usage.compactMap(\.groupID))
        var byFirearm: [FirearmID: [ShotGroup]] = [:]
        for g in groups { if let f = g.firearmID { byFirearm[f, default: []].append(g) } }
        let firearmsUsed = Set(byFirearm.keys).union(usage.map(\.firearmID))
        let summaries = firearmsUsed.compactMap { id -> SessionFirearmSummary? in
            guard let f = app.firearm(id) else { return nil }
            let gs = byFirearm[id] ?? []
            return SessionFirearmSummary(
                firearm: f, groups: gs, groupsWithoutRounds: gs.filter { !withRounds.contains($0.id) },
                recorded: RoundCount(usage.filter { $0.firearmID == id && $0.source != .priorEstimate })
            )
        }.sorted { $0.firearm.displayName.localizedCaseInsensitiveCompare($1.firearm.displayName) == .orderedAscending }
        return SessionCloseSummary(
            firearms: summaries,
            unassignedGroups: groups.filter { $0.firearmID == nil },
            unresolvedCaptures: captures.filter { $0.review != .reviewed }
        )
    }

    /// Records rounds for a group; defaults to the shot count the user gave.
    public func setRounds(_ group: ShotGroup, _ rounds: Int?) {
        app.perform { try $0.setGroupRounds(group.id, rounds: rounds) }
        refresh()
    }

    /// Fills unset group counts from the expected shot count, where known.
    public func fillRoundsFromShotCounts(for firearm: FirearmID) {
        guard let summary = closeSummary()?.firearms.first(where: { $0.id == firearm }) else { return }
        app.perform { store in
            for g in summary.groupsWithoutRounds { if let n = g.expectedShots { try store.setGroupRounds(g.id, rounds: n) } }
        }
        refresh()
    }

    public func reconcile(firearm: FirearmID, statedTotal: Int) -> Reconciliation? {
        guard let s = session else { return nil }
        return app.read { try $0.reconcile(session: s.id, firearm: firearm, statedTotal: statedTotal) }
    }

    public func confirmResidual(firearm: FirearmID, rounds: Int) {
        guard let s = session else { return }
        app.perform { try $0.confirmResidual(session: s.id, firearm: firearm, rounds: rounds, at: app.now) }
    }

    public func addUnscored(firearm: FirearmID, rounds: Int?, quality: CountQuality = .exact) {
        guard let s = session else { return }
        let entry = UsageEntry(firearmID: firearm, sessionID: s.id, setupRevisionID: app.read { try $0.activeRevision(for: firearm, at: app.now)?.id } ?? nil,
                               source: .unscored, rounds: rounds, quality: quality,
                               time: .exact(app.now, timeZone: TimeZone(identifier: s.timeZoneID) ?? .current), createdAt: app.now)
        app.perform { try $0.addUsage(entry) }
    }

    public func addExpense(_ amount: Money, category: String, notes: String? = nil) {
        guard let s = session else { return }
        app.perform { try $0.addExpense(Expense(amount: amount, category: category, incurredAt: app.now, notes: notes?.nilIfBlank, links: [.session(s.id)], createdAt: app.now)) }
    }

    /// Closes the session. Unresolved photos stay in the review queue.
    public func close() {
        guard let s = session else { return }
        app.perform { try $0.endSession(s.id, at: app.now) }
        session = nil
        lastSaved = nil
        refresh()
    }
}

extension String {
    var nilIfBlank: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}

extension Optional where Wrapped == String {
    var nilIfBlank: String? { self?.nilIfBlank }
}
