import Foundation
import Observation

/// One group's scorecard, with corrections that are logged and can be undone.
@MainActor
@Observable
public final class GroupDetailModel {
    public let app: AppModel
    public let groupID: GroupID
    public private(set) var card: Scorecard?
    public private(set) var captures: [Capture] = []
    public private(set) var rounds: UsageEntry?
    /// Revisions of this group's firearm, for a setup correction.
    public private(set) var revisions: [SetupRevision] = []
    /// The most recent correction made here, offered for undo.
    public private(set) var lastCorrection: AuditBatchID?
    public private(set) var history: [AuditEvent] = []

    public init(app: AppModel, groupID: GroupID) {
        self.app = app
        self.groupID = groupID
    }

    public func refresh() {
        app.read { store in
            card = try store.scorecard(groupID)
            captures = try store.captures(group: groupID)
            if let f = card?.group.firearmID {
                rounds = try store.usage(firearm: f).first { $0.groupID == groupID }
                revisions = try store.setupHistory(for: f).revisions
            } else {
                rounds = nil
                revisions = []
            }
            history = try store.auditEvents(entityID: groupID.description)
        }
    }

    public var group: ShotGroup? { card?.group }

    public var metricRows: [(label: String, value: String)] {
        guard let card else { return [] }
        let e = card.evaluation
        let m = e.metrics
        var rows: [(String, String)] = [
            ("Located", "\(e.located)"),
            ("Not located", "\(e.unlocated)"),
            ("Confirmed misses", "\(e.confirmedMisses)"),
        ]
        if e.pending > 0 { rows.append(("Awaiting review", "\(e.pending)")) }
        if let d = e.countDiscrepancy { rows.append(("Differs from count", "\(d > 0 ? "+" : "")\(d)")) }
        if e.needsCalibration {
            rows.append(("Measurements", "Calibrate the photo to measure"))
        } else {
            if let c = m?.centerOffset { rows.append(("Center offset", Format.offset(c))) }
            rows.append(("Mean radius", Format.millimeters(m?.meanRadius)))
            rows.append(("Extreme spread", Format.millimeters(m?.extremeSpread)))
            rows.append(("Horizontal SD", Format.millimeters(m?.horizontalSD)))
            rows.append(("Vertical SD", Format.millimeters(m?.verticalSD)))
            if let m, !m.establishesRepeatability, m.count == 1 { rows.append(("Note", "One mark locates a center but not a spread")) }
        }
        if let s = card.score {
            rows.append(("Score", "\(s.total)\(s.isComplete ? "" : " (\(s.unresolved) unresolved)")"))
            rows.append(("X count", "\(s.xCount)"))
            if s.ambiguous > 0 { rows.append(("On a line", "\(s.ambiguous) to check")) }
        }
        return rows
    }

    /// The marked observations of the accepted result, numbered as on the photo.
    public var numberedMarks: [(number: Int, observation: ShotObservation, label: String)] {
        guard let card else { return [] }
        return card.observations.filter { $0.kind == .hit }.enumerated().map { i, o in
            (i + 1, o, Format.markLabel(number: i + 1, target: o.target, count: o.count))
        }
    }

    // MARK: Corrections

    /// Corrects which setup this group was shot with. Only this group changes.
    public func correctSetup(to ref: SetupReference) {
        lastCorrection = app.perform { try $0.correctSetups([groupID: ref]) }
        refresh()
    }

    public func undoLastCorrection() {
        guard let batch = lastCorrection else { return }
        if app.perform({ try $0.undo(batch) }) != nil { lastCorrection = nil }
        refresh()
    }

    public func assign(_ firearm: FirearmID) {
        app.perform { try $0.assignFirearm(groupID, to: firearm) }
        refresh()
    }

    public func setDistance(_ d: ShootingDistance?) {
        app.perform { try $0.setGroupDistance(groupID, d) }
        refresh()
    }

    public func setRounds(_ n: Int?, quality: CountQuality = .exact) {
        app.perform { try $0.setGroupRounds(groupID, rounds: n, quality: quality) }
        refresh()
    }

    public func updateDetails(ammunition: String?, expectedShots: Int?, notes: String?) {
        guard var g = group else { return }
        g.ammunition = ammunition.nilIfBlank
        g.expectedShots = expectedShots
        g.notes = notes.nilIfBlank
        app.perform { try $0.updateGroupDetails(g) }
        refresh()
    }

    /// Tags the group with its course of fire. Not equipment history, so no setup changes.
    public func setFire(_ type: FireType?, timeLimit: TimeInterval?) {
        guard var g = group else { return }
        g.fireType = type
        g.timeLimit = timeLimit.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        app.perform { try $0.updateGroupDetails(g) }
        refresh()
    }
}

/// Locks the journal behind Face ID or the device passcode and hides it in the app switcher.
public protocol Authenticator {
    func authenticate(reason: String) async -> Bool
}

public enum ScenePhaseValue: Sendable { case active, inactive, background }

@MainActor
@Observable
public final class PrivacyLock {
    public var isEnabled: Bool
    /// Seconds in the background before the journal locks again. Zero locks at once.
    public var timeout: TimeInterval
    public private(set) var isLocked: Bool
    /// True whenever the app is not frontmost, so the switcher snapshot shows nothing.
    public private(set) var isObscured = false
    private var backgroundedAt: Date?

    public init(isEnabled: Bool, timeout: TimeInterval = 60) {
        self.isEnabled = isEnabled
        self.timeout = timeout
        isLocked = isEnabled
    }

    public func scene(_ phase: ScenePhaseValue, at now: Date = Date()) {
        switch phase {
        case .active:
            isObscured = false
            if isEnabled, let since = backgroundedAt, now.timeIntervalSince(since) >= timeout { isLocked = true }
            backgroundedAt = nil
        case .inactive:
            isObscured = true
        case .background:
            isObscured = true
            if backgroundedAt == nil { backgroundedAt = now }
        }
    }

    @discardableResult
    public func unlock(with authenticator: Authenticator, reason: String = "Unlock your journal") async -> Bool {
        guard isLocked else { return true }
        if await authenticator.authenticate(reason: reason) { isLocked = false }
        return !isLocked
    }

    public func setEnabled(_ on: Bool) {
        isEnabled = on
        if !on { isLocked = false }
    }
}

/// Export and backup files for sharing through the system share sheet or Files.
@MainActor
public struct DataTransfer {
    public let app: AppModel

    public init(app: AppModel) {
        self.app = app
    }

    /// Writes the four CSV files into a new folder and returns their URLs.
    public func exportCSV(into directory: URL) -> [URL]? {
        app.read { store in
            let csv = try store.exportCSV()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let files = [("centroid-groups.csv", csv.groups), ("centroid-observations.csv", csv.observations),
                         ("centroid-usage.csv", csv.usage), ("centroid-care.csv", csv.care)]
            return try files.map { name, text in
                let url = directory.appendingPathComponent(name)
                try Data(text.utf8).write(to: url, options: .atomic)
                return url
            }
        }
    }

    /// Writes a backup folder. A private backup needs a passphrase and should only be
    /// offered after the user has authenticated.
    public func backup(into directory: URL, includePrivate: Bool, passphrase: String?) -> URL? {
        app.read { store in
            try store.writeBackup(to: directory, includePrivate: includePrivate, passphrase: passphrase)
            return directory
        }
    }

    public func preview(_ directory: URL, passphrase: String?) -> RestorePreview? {
        app.read { try $0.previewRestore(from: directory, passphrase: passphrase) }
    }

    public func restore(_ directory: URL, passphrase: String?) -> RestorePreview? {
        app.perform { try $0.restore(from: directory, passphrase: passphrase) }
    }

    /// Plain-language lines for a restore preview.
    public static func describe(_ p: RestorePreview) -> [String] {
        let names: [String: String] = [
            "firearm": "firearms", "accessory": "accessories", "setup_revision": "setup revisions", "session": "sessions",
            "shot_group": "groups", "capture": "photos", "usage_entry": "usage records", "care_event": "care records",
            "firearm_private": "private firearm details", "accessory_private": "private accessory details",
        ]
        var lines = names.keys.sorted().compactMap { key -> String? in
            guard let c = p.tables[key], c.new > 0 else { return nil }
            return "\(c.new) new \(names[key]!)"
        }
        if lines.isEmpty { lines.append("Nothing new: everything in this backup is already here") }
        if !p.conflicts.isEmpty {
            lines.append("\(p.conflicts.count) record\(p.conflicts.count == 1 ? "" : "s") differ from this device and will be left as they are")
        }
        return lines
    }
}
