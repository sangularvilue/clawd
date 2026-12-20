import Foundation

public enum TimePrecision: String, Hashable, Codable, Sendable {
    /// A specific moment.
    case exact
    /// Only the calendar day is known, in the recorded time zone.
    case day
}

/// When something happened, with how precisely it is known.
///
/// Effective time (when it happened) is always kept apart from creation time (when
/// it was written down), so backfilled records sort by what they describe.
public struct RecordedTime: Hashable, Codable, Sendable {
    /// For `.day` precision, the start of that day in `timeZoneID`.
    public let instant: Date
    public let precision: TimePrecision
    public let timeZoneID: String

    public static func exact(_ date: Date, timeZone: TimeZone = .current) -> RecordedTime {
        RecordedTime(instant: date, precision: .exact, timeZoneID: timeZone.identifier)
    }

    public static func day(_ date: Date, timeZone: TimeZone = .current) -> RecordedTime {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return RecordedTime(instant: calendar.startOfDay(for: date), precision: .day, timeZoneID: timeZone.identifier)
    }

    public init(instant: Date, precision: TimePrecision, timeZoneID: String) {
        self.instant = instant
        self.precision = precision
        self.timeZoneID = timeZoneID
    }

    public var timeZone: TimeZone { TimeZone(identifier: timeZoneID) ?? TimeZone(identifier: "UTC")! }

    /// The calendar day as yyyy-MM-dd in `zone`.
    public func dayKey(in zone: TimeZone? = nil) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone ?? timeZone
        let c = calendar.dateComponents([.year, .month, .day], from: instant)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Whether this time is known to fall before or after `other`.
    ///
    /// Two events on the same day are ordered only when both carry an exact time.
    public func order(relativeTo other: RecordedTime) -> TemporalOrder {
        let zone = other.timeZone
        let mine = dayKey(in: zone)
        let theirs = other.dayKey(in: zone)
        if mine != theirs { return mine < theirs ? .before : .after }
        guard precision == .exact, other.precision == .exact, instant != other.instant else { return .unclear }
        return instant < other.instant ? .before : .after
    }
}

public enum TemporalOrder: String, Hashable, Codable, Sendable {
    case before, after, unclear
}
