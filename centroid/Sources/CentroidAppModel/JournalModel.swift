import Foundation
import Observation

/// One group as listed in the journal: always shown with what was pinned at capture.
public struct GroupRow: Identifiable, Hashable, Sendable {
    public let group: ShotGroup
    public let firearmLabel: String
    public let setup: StatusLabel
    public let distance: String
    /// "Timed fire · 20 s", when recorded.
    public let fire: String?
    public let status: StatusLabel
    /// "5 shots · 12.4 mm mean radius", or what is missing.
    public let summary: String
    public let score: String?
    /// The photo to show as a preview.
    public let previewMediaID: MediaID?
    public var id: GroupID { group.id }
}

public struct JournalEntry: Identifiable, Hashable, Sendable {
    public let session: Session
    public let groups: [GroupRow]
    public let photoCount: Int
    public let unresolvedPhotos: Int
    /// Distinct distances and setup names, as badges.
    public let distanceBadges: [String]
    public let setupBadges: [String]
    /// Distinct courses of fire, such as "Slow fire" and "Rapid fire".
    public let fireBadges: [String]
    public var id: SessionID { session.id }
}

@MainActor
@Observable
public final class JournalModel {
    public let app: AppModel
    public var query = ""
    public private(set) var entries: [JournalEntry] = []

    public init(app: AppModel) {
        self.app = app
    }

    public func refresh() {
        entries = (app.read { store in try store.sessions().map { try Self.entry($0, store: store) } } ?? [])
    }

    /// Matches firearm, setup, distance, course of fire, ammunition, location, notes and date.
    public var filtered: [JournalEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return entries }
        return entries.filter { e in
            var haystack = [e.session.venue ?? "", e.session.notes ?? "", Format.day.string(from: e.session.startedAt)]
            haystack += e.distanceBadges + e.setupBadges + e.fireBadges
            for row in e.groups { haystack += [row.firearmLabel, row.fire ?? "", row.group.ammunition ?? "", row.group.notes ?? ""] }
            return haystack.contains { $0.lowercased().contains(q) }
        }
    }

    /// Entries grouped under month headings.
    public var sections: [(title: String, entries: [JournalEntry])] {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMM yyyy")
        var order: [String] = []
        var map: [String: [JournalEntry]] = [:]
        for e in filtered {
            let key = f.string(from: e.session.startedAt)
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(e)
        }
        return order.map { ($0, map[$0]!) }
    }

    public static func entry(_ s: Session, store: CentroidStore) throws -> JournalEntry {
        let groups = try store.groups(session: s.id)
        let captures = try store.captures(session: s.id)
        var rows: [GroupRow] = []
        for g in groups { rows.append(try row(g, store: store)) }
        var distances: [String] = []
        for g in groups { let d = Format.distance(g.distance); if g.distance != nil && !distances.contains(d) { distances.append(d) } }
        var setups: [String] = []
        for r in rows where !setups.contains(r.setup.text) { setups.append(r.setup.text) }
        var fires: [String] = []
        for g in groups { if let t = g.fireType?.label, !fires.contains(t) { fires.append(t) } }
        return JournalEntry(
            session: s, groups: rows, photoCount: captures.count,
            unresolvedPhotos: captures.filter { $0.review != .reviewed }.count,
            distanceBadges: distances, setupBadges: setups, fireBadges: fires
        )
    }

    public static func row(_ g: ShotGroup, store: CentroidStore) throws -> GroupRow {
        let card = try store.scorecard(g.id)
        let e = card.evaluation
        var parts: [String] = []
        if card.analysis == nil {
            parts.append(g.expectedShots.map { "\(Format.shots($0)) · not marked" } ?? "Not marked")
        } else {
            parts.append(Format.shots(e.confirmedShots))
            if let mr = e.metrics?.meanRadius { parts.append("\(Format.millimeters(mr)) mean radius") }
            else if e.needsCalibration { parts.append("not calibrated") }
            else if e.located < 2 { parts.append("too few located for spread") }
            if let d = e.countDiscrepancy { parts.append("\(d > 0 ? "+" : "")\(d) vs count") }
        }
        let preview = try store.captures(group: g.id).first?.mediaID
        return GroupRow(
            group: g, firearmLabel: card.firearmLabel ?? "Unassigned",
            setup: Format.setup(g.setup, revision: card.setup),
            distance: Format.distance(g.distance), fire: Format.fire(g.fireType, limit: g.timeLimit), status: Format.status(g.status),
            summary: parts.joined(separator: " · "),
            score: card.score.map { s in "\(s.total)\(s.xCount > 0 ? " · \(s.xCount)X" : "")\(s.isComplete ? "" : "+")" },
            previewMediaID: preview
        )
    }
}

/// A photo waiting for review, with what it was recorded as.
public struct ReviewItem: Identifiable, Hashable, Sendable {
    public let capture: Capture
    public let group: ShotGroup?
    public let title: String
    public let status: StatusLabel
    public var date: Date { capture.capturedAt ?? capture.importedAt }
    public var id: CaptureID { capture.id }
}

/// The Today tab: what to resume, what needs review, and care that is due.
@MainActor
@Observable
public final class TodayModel {
    public let app: AppModel
    public private(set) var recent: [JournalEntry] = []
    public private(set) var review: [ReviewItem] = []
    public private(set) var upcoming: [(reminder: Reminder, firearm: Firearm?, basis: String)] = []

    public init(app: AppModel) {
        self.app = app
    }

    public func refresh() {
        recent = app.read { store in try store.sessions().prefix(3).map { try JournalModel.entry($0, store: store) } } ?? []
        review = app.read { store in
            try app.reviewQueue.map { c in
                let g = try store.groups(capture: c.id).first
                let title = g.map { $0.firearmLabel ?? "Unassigned" } ?? (c.source == .batchImport ? "Imported photo" : "Photo")
                return ReviewItem(capture: c, group: g, title: title, status: Format.review(c.review))
            }
        } ?? []
        let soon = app.now.addingTimeInterval(14 * 24 * 3600)
        upcoming = (app.read { store -> [(Reminder, Firearm?, String)] in
            try store.reminders().compactMap { r in
                if case .completed = r.state { return nil }
                let since = try r.firearmID.map { try store.sinceCleaning(firearm: $0) }
                let due = r.isDue(now: app.now, sinceCleaning: since)
                var include = due
                if case .date(let d) = r.basis, d <= soon { include = true }
                if case .snoozed(let until) = r.state, until > app.now { include = false }
                return include ? (r, app.firearm(r.firearmID), r.basisDescription(sinceCleaning: since)) : nil
            }
        } ?? []).map { (reminder: $0.0, firearm: $0.1, basis: $0.2) }
    }

    /// The first-use state: nothing recorded yet.
    public var isEmpty: Bool { !app.hasAnyRecords }

    public var unresolvedCount: Int { app.reviewQueue.count }
}
