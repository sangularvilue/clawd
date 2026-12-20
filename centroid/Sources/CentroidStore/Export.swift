import CentroidCore
import CentroidMeasure
import Foundation

/// Spreadsheet exports for sharing and analysis elsewhere.
///
/// Ordinary exports carry stable identifiers, explicit units and UTC timestamps, and
/// leave out serials, receipts, venue, notes and equipment photos by construction:
/// none of those columns are read here.
public struct CSVExport: Sendable {
    public let groups: String
    public let observations: String
    public let usage: String
    public let care: String
}

extension CentroidStore {
    public func exportCSV() throws -> CSVExport {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        iso.timeZone = TimeZone(identifier: "UTC")
        func t(_ d: Date?) -> String { d.map(iso.string) ?? "" }
        func n(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "" }
        func i(_ v: Int?) -> String { v.map(String.init) ?? "" }

        var groups = CSV(header: [
            "group_id", "session_id", "session_started_at_utc", "group_started_at_utc", "firearm_id", "firearm_label",
            "setup_state", "setup_revision_id", "setup_name", "setup_combination_key", "setup_components",
            "distance_entered", "distance_unit", "distance_m", "ammunition", "expected_shots", "fire_type", "time_limit_s",
            "located", "unlocated", "confirmed_misses", "pending_review", "count_discrepancy",
            "center_x_mm", "center_y_mm", "mean_radius_mm", "extreme_spread_mm", "sd_x_mm", "sd_y_mm",
            "score", "x_count", "score_complete", "ambiguous_marks", "target_code", "target_version", "rule_id", "rule_version",
            "analysis_id", "algorithm", "algorithm_version", "status",
        ])
        var observations = CSV(header: [
            "observation_id", "analysis_id", "group_id", "capture_id", "analysis_state", "kind", "count",
            "x_mm", "y_mm", "image_x_px", "image_y_px", "confidence", "review", "prior_observation_id",
        ])
        var sessionStarts: [SessionID: Date] = [:]
        for s in try sessions() { sessionStarts[s.id] = s.startedAt }

        for g in try allGroups() {
            let card = try scorecard(g.id)
            let e = card.evaluation
            let m = e.metrics
            let a = card.analysis
            groups.append([
                g.id.description, g.sessionID.description, t(sessionStarts[g.sessionID]), t(g.startedAt),
                g.firearmID?.description ?? "", card.firearmLabel ?? "",
                setupState(g.setup), g.setup.revisionID?.description ?? "", card.setup?.name ?? "",
                card.setup?.combinationKey ?? "",
                card.setup?.items.map { "\($0.slot.rawValue)=\($0.state.rawValue):\($0.label)" }.joined(separator: "; ") ?? "",
                g.distance.map { String($0.enteredValue) } ?? "", g.distance?.unit.rawValue ?? "", n(g.distance?.meters),
                g.ammunition ?? "", i(g.expectedShots), g.fireType?.label ?? "", n(g.timeLimit),
                String(e.located), String(e.unlocated), String(e.confirmedMisses), String(e.pending), i(e.countDiscrepancy),
                n(m?.center?.x), n(m?.center?.y), n(m?.meanRadius), n(m?.extremeSpread), n(m?.horizontalSD), n(m?.verticalSD),
                i(card.score?.total), i(card.score?.xCount), card.score.map { $0.isComplete ? "yes" : "no" } ?? "",
                i(card.score?.ambiguous), a?.targetCode ?? "", i(a?.targetVersion), a?.ruleID ?? "", i(a?.ruleVersion),
                a?.id.description ?? "", a?.algorithm ?? "", a?.algorithmVersion ?? "", g.status.rawValue,
            ])
            for analysis in try analyses(group: g.id) {
                for o in try self.observations(analysis: analysis.id) {
                    observations.append([
                        o.id.description, analysis.id.description, g.id.description, analysis.captureID?.description ?? "",
                        analysis.state.rawValue, o.kind.rawValue, String(o.count), n(o.target?.x), n(o.target?.y),
                        n(o.image?.x), n(o.image?.y), n(o.confidence), o.review.rawValue, o.priorObservationID?.description ?? "",
                    ])
                }
            }
        }

        var usage = CSV(header: [
            "usage_id", "firearm_id", "session_id", "group_id", "setup_revision_id", "source", "rounds", "quality",
            "time_utc", "time_precision", "time_zone",
        ])
        var care = CSV(header: [
            "care_id", "firearm_id", "accessory_ids", "kind", "scope", "performed_at_utc", "precision", "time_zone", "visit_id",
        ])
        for f in try firearms(includeArchived: true) {
            for u in try self.usage(firearm: f.id) {
                usage.append([
                    u.id.description, u.firearmID.description, u.sessionID?.description ?? "", u.groupID?.description ?? "",
                    u.setupRevisionID?.description ?? "", u.source.rawValue, i(u.rounds), u.quality.rawValue,
                    t(u.time.instant), u.time.precision.rawValue, u.time.timeZoneID,
                ])
            }
        }
        for c in try allCareEvents() {
            care.append([
                c.id.description, c.firearmID?.description ?? "", c.accessoryIDs.map(\.description).joined(separator: " "),
                c.kind.rawValue, c.scope.rawValue, t(c.performed.instant), c.performed.precision.rawValue,
                c.performed.timeZoneID, c.visitID?.uuidString.lowercased() ?? "",
            ])
        }
        return CSVExport(groups: groups.text, observations: observations.text, usage: usage.text, care: care.text)
    }
}

struct CSV {
    private var lines: [String]
    init(header: [String]) { lines = [header.joined(separator: ",")] }

    mutating func append(_ fields: [String]) {
        lines.append(fields.map(CSV.escape).joined(separator: ","))
    }

    var text: String { lines.joined(separator: "\r\n") + "\r\n" }

    static func escape(_ field: String) -> String {
        var f = field
        // A text cell starting with a formula character would run as a formula in a spreadsheet.
        if let first = f.first, "=+-@\t\r".contains(first), Double(f) == nil { f = "'" + f }
        if f.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) {
            return "\"" + f.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return f
    }
}
