import Foundation

/// A state shown with both a symbol and words, never by color alone.
public struct StatusLabel: Hashable, Sendable {
    public let text: String
    /// An SF Symbol name.
    public let symbol: String
    public let tone: Tone

    public enum Tone: String, Sendable { case neutral, attention, good }

    public init(text: String, symbol: String, tone: Tone) {
        self.text = text
        self.symbol = symbol
        self.tone = tone
    }
}

/// Display text shared by every screen. Numbers use tabular figures in the views.
public enum Format {
    public static func distance(_ d: ShootingDistance?) -> String {
        d?.label ?? "Distance unknown"
    }

    public static func millimeters(_ value: Double?, digits: Int = 1) -> String {
        guard let value else { return "—" }
        return String(format: "%.\(digits)f mm", value)
    }

    /// "4.2 mm right, 1.0 mm high".
    public static func offset(_ p: TargetPoint, spoken: Bool = false) -> String {
        let unit = spoken ? " millimeters" : " mm"
        let x = abs(p.x) < 0.05 ? "centered" : String(format: "%.1f", abs(p.x)) + unit + (p.x > 0 ? " right" : " left")
        let y = abs(p.y) < 0.05 ? "level" : String(format: "%.1f", abs(p.y)) + unit + (p.y > 0 ? " high" : " low")
        return "\(x), \(y)"
    }

    public static func rounds(_ count: RoundCount) -> String { count.recordedDescription }

    /// "20 s", "1.5 s", "2 min 30 s", "10 min".
    public static func timeLimit(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds > 0 else { return "No time limit" }
        let whole = seconds.rounded()
        guard abs(seconds - whole) < 0.001, whole >= 60 else { return String(format: "%g s", seconds) }
        let m = Int(whole) / 60, s = Int(whole) % 60
        return s == 0 ? "\(m) min" : "\(m) min \(s) s"
    }

    /// "Timed fire · 20 s", "Rapid fire", "20 s limit", or nil when neither is recorded.
    public static func fire(_ type: FireType?, limit: TimeInterval?) -> String? {
        switch (type, limit) {
        case (nil, nil): nil
        case (let t?, nil): t.label
        case (nil, let l?): "\(timeLimit(l)) limit"
        case (let t?, let l?): "\(t.label) · \(timeLimit(l))"
        }
    }

    public static func sinceCleaning(_ s: SinceCleaning) -> String { s.description }

    public static func lastCleaning(_ s: SinceCleaning, formatter: DateFormatter = Format.day) -> String {
        guard let c = s.lastCleaning else { return "No cleaning recorded" }
        return formatter.string(from: c.performed.instant)
    }

    public static let day: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    public static let dayAndTime: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    public static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    /// VoiceOver text for a numbered mark.
    public static func markLabel(number: Int, target: TargetPoint?, count: Int) -> String {
        var text = "Mark \(number)"
        if count > 1 { text += ", \(count) overlapping shots" }
        if let target {
            text += ", " + (count > 1 ? "hole " : "") + offset(target, spoken: true)
        } else {
            text += ", position not measured"
        }
        return text
    }

    public static func review(_ r: CaptureReview) -> StatusLabel {
        switch r {
        case .unreviewed: StatusLabel(text: "Needs review", symbol: "exclamationmark.circle", tone: .attention)
        case .deferred: StatusLabel(text: "Saved for later", symbol: "clock", tone: .neutral)
        case .reviewed: StatusLabel(text: "Reviewed", symbol: "checkmark.circle", tone: .good)
        }
    }

    public static func status(_ g: GroupStatus) -> StatusLabel {
        switch g {
        case .open: StatusLabel(text: "Shooting", symbol: "scope", tone: .neutral)
        case .awaitingReview: StatusLabel(text: "Needs review", symbol: "exclamationmark.circle", tone: .attention)
        case .deferred: StatusLabel(text: "Saved for later", symbol: "clock", tone: .neutral)
        case .reviewed: StatusLabel(text: "Reviewed", symbol: "checkmark.circle", tone: .good)
        }
    }

    public static func setup(_ ref: SetupReference, revision: SetupRevision?) -> StatusLabel {
        switch ref {
        case .revision: StatusLabel(text: revision?.name ?? "Setup", symbol: "wrench.and.screwdriver", tone: .neutral)
        case .unknown: StatusLabel(text: "Setup unknown", symbol: "questionmark.circle", tone: .attention)
        case .mixed: StatusLabel(text: "Mixed setups", symbol: "square.stack.3d.up", tone: .attention)
        }
    }

    public static func careKind(_ k: CareKind) -> (title: String, symbol: String) {
        switch k {
        case .cleaned: ("Cleaned", "sparkles")
        case .inspected: ("Inspected", "magnifyingglass")
        case .serviced: ("Serviced", "wrench.adjustable")
        case .partReplaced: ("Part replaced", "arrow.triangle.2.circlepath")
        case .other: ("Other", "ellipsis.circle")
        }
    }

    public static func money(_ m: Money) -> String {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = m.currency
        let digits = f.maximumFractionDigits
        let value = Double(m.minorUnits) / pow(10, Double(digits))
        return f.string(from: NSNumber(value: value)) ?? "\(m.currency) \(value)"
    }

    /// "5 shots", "1 shot".
    public static func shots(_ n: Int) -> String { n == 1 ? "1 shot" : "\(n) shots" }
    public static func holes(_ n: Int) -> String { n == 1 ? "1 hole" : "\(n) holes" }

    public static func groups(_ n: Int) -> String { n == 1 ? "1 group" : "\(n) groups" }
}

/// Typical hole diameters, offered as a starting value the user can change. Edge gauging
/// needs it; nothing else depends on it.
public enum HoleSize {
    public static func guess(chambering: String?) -> Double? {
        guard let c = chambering?.lowercased().replacingOccurrences(of: " ", with: "") else { return nil }
        let table: [(keys: [String], mm: Double)] = [
            ([".177", "4.5mm"], 4.5),
            ([".22", "22lr", "5.56", ".223", "5.7"], 5.6),
            (["6.5"], 6.7),
            ([".308", "7.62", ".30-06", "30-06", ".300"], 7.8),
            (["9mm", "9x19", ".380", ".38", ".357", "9×19"], 9.0),
            ([".40", "10mm"], 10.2),
            ([".44"], 10.9),
            ([".45"], 11.5),
        ]
        return table.first { row in row.keys.contains { c.contains($0) } }?.mm
    }
}
