import Foundation

public enum LengthUnit: String, Codable, Sendable, CaseIterable {
    case meters = "m"
    case yards = "yd"
    case feet = "ft"

    public var metersPerUnit: Double {
        switch self {
        case .meters: 1
        case .yards: 0.9144
        case .feet: 0.3048
        }
    }
}

/// A shooting distance as the user entered it.
///
/// The entry and its unit are kept exactly, alongside the value in meters, so that
/// 10 yd is never silently rewritten as 9.14 m or merged with 10 m.
/// An unknown distance is represented by the absence of a value (`nil`), never by zero.
public struct ShootingDistance: Hashable, Codable, Sendable {
    public let enteredValue: Double
    public let unit: LengthUnit

    public init?(_ value: Double, _ unit: LengthUnit) {
        guard value.isFinite, value > 0 else { return nil }
        self.enteredValue = value
        self.unit = unit
    }

    public var meters: Double { enteredValue * unit.metersPerUnit }

    /// Groups whose distances share this key may be compared as "the same distance".
    ///
    /// The key is the physical distance rounded to the centimeter, so 10 yd and 30 ft
    /// share a key while 10 yd and 10 m do not.
    public var comparisonKey: Int { Int((meters * 100).rounded()) }

    /// The original entry, for display: "10 yd", "25 m", "7.5 m".
    public var label: String {
        let number = enteredValue.rounded() == enteredValue
            ? String(Int(enteredValue))
            : String(format: "%g", enteredValue)
        return "\(number) \(unit.rawValue)"
    }
}

extension Optional where Wrapped == ShootingDistance {
    /// Unknown distances never fall into a distance-specific series.
    public func matches(_ other: ShootingDistance) -> Bool {
        guard let self else { return false }
        return self.comparisonKey == other.comparisonKey
    }
}
