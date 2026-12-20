import Foundation

/// Measurements of one group of confirmed, located impacts.
///
/// Every spread measure is `nil` below two observations: a single mark can locate a
/// center but cannot establish repeatability. Nothing is discarded as an outlier.
public struct GroupMetrics: Equatable, Sendable {
    /// Number of located impacts that went into the calculation.
    public let count: Int
    /// Arithmetic mean of the impact coordinates. Nil when there are none.
    public let center: TargetPoint?
    /// Group center minus the selected reference, as signed components.
    public let centerOffset: TargetPoint?
    /// Mean Euclidean distance of each impact from the group center.
    public let meanRadius: Double?
    /// Largest center-to-center distance between any two impacts.
    public let extremeSpread: Double?
    /// Sample standard deviation of x, denominator n - 1.
    public let horizontalSD: Double?
    /// Sample standard deviation of y, denominator n - 1.
    public let verticalSD: Double?

    public var establishesRepeatability: Bool { count >= 2 }

    /// - Parameters:
    ///   - impacts: confirmed impact coordinates in millimeters.
    ///   - reference: the selected reference point (the chosen aim point or the
    ///     printed scoring center); offsets are measured from it.
    public init(impacts: [TargetPoint], reference: TargetPoint = .zero) {
        let n = impacts.count
        count = n
        guard n > 0 else {
            center = nil; centerOffset = nil; meanRadius = nil
            extremeSpread = nil; horizontalSD = nil; verticalSD = nil
            return
        }
        let cx = impacts.map(\.x).reduce(0, +) / Double(n)
        let cy = impacts.map(\.y).reduce(0, +) / Double(n)
        let c = TargetPoint(x: cx, y: cy)
        center = c
        centerOffset = c - reference

        guard n >= 2 else {
            meanRadius = nil; extremeSpread = nil; horizontalSD = nil; verticalSD = nil
            return
        }
        meanRadius = impacts.map { $0.distance(to: c) }.reduce(0, +) / Double(n)

        var spread = 0.0
        for i in 0..<n {
            for j in (i + 1)..<n {
                spread = max(spread, impacts[i].distance(to: impacts[j]))
            }
        }
        extremeSpread = spread

        let denominator = Double(n - 1)
        horizontalSD = (impacts.map { ($0.x - cx) * ($0.x - cx) }.reduce(0, +) / denominator).squareRoot()
        verticalSD = (impacts.map { ($0.y - cy) * ($0.y - cy) }.reduce(0, +) / denominator).squareRoot()
    }
}

/// Converts between linear size on paper and angle, for display only.
/// Stored values are always millimeters.
public enum AngularSize {
    /// Minutes of angle subtended by `millimeters` at `distance`.
    public static func moa(millimeters: Double, at distance: ShootingDistance) -> Double {
        atan2(millimeters / 1000, distance.meters) * 180 / .pi * 60
    }

    /// Milliradians subtended by `millimeters` at `distance`.
    public static func mil(millimeters: Double, at distance: ShootingDistance) -> Double {
        atan2(millimeters / 1000, distance.meters) * 1000
    }
}
