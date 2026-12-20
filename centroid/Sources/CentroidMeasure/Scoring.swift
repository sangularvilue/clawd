import Foundation

/// One scoring ring: a hole whose gauged distance from the scoring center is at most
/// `outerRadiusMM` scores at least `value`.
public struct Ring: Hashable, Codable, Sendable {
    public let value: Int
    public let outerRadiusMM: Double

    public init(value: Int, outerRadiusMM: Double) {
        self.value = value
        self.outerRadiusMM = outerRadiusMM
    }
}

/// The scoring geometry of one bull, versioned so a stored score always names the
/// exact geometry it was computed against.
public struct RingTarget: Hashable, Codable, Sendable {
    public let code: String
    public let version: Int
    /// Rings ordered from the innermost (highest value) outward.
    public let rings: [Ring]
    /// Radius of the X ring, if the target has one. X counts are a tie-breaker and do
    /// not change the ring value.
    public let xRadiusMM: Double?

    public init(code: String, version: Int, rings: [Ring], xRadiusMM: Double? = nil) {
        self.code = code
        self.version = version
        self.rings = rings.sorted { $0.outerRadiusMM < $1.outerRadiusMM }
        self.xRadiusMM = xRadiusMM
    }

    public static var catalog: [RingTarget] { [PrintedTemplate.tenRing] }

    public static func lookup(code: String, version: Int) -> RingTarget? {
        catalog.first { $0.code == code && $0.version == version }
    }
}

/// How a hole is gauged against a ring line.
public enum Gauging: String, Hashable, Codable, Sendable {
    /// The hole scores the higher ring if any part of it touches the line,
    /// so the gauged distance is the center distance minus the hole radius.
    case edge
    /// Only the position of the hole's center counts.
    case center
}

/// A versioned scoring convention. Reanalysis under a new rule version produces a new
/// candidate result; it never rewrites a stored one.
public struct ScoringRule: Hashable, Codable, Sendable {
    public let id: String
    public let version: Int
    public let gauging: Gauging
    /// A hole whose gauged edge lies within this distance of a ring line is flagged for
    /// review instead of being decided silently. Covers mark placement and calibration error.
    public let boundaryToleranceMM: Double

    public init(id: String, version: Int, gauging: Gauging, boundaryToleranceMM: Double) {
        self.id = id
        self.version = version
        self.gauging = gauging
        self.boundaryToleranceMM = boundaryToleranceMM
    }

    public static let edgeV1 = ScoringRule(id: "edge", version: 1, gauging: .edge, boundaryToleranceMM: 0.5)
    public static let centerV1 = ScoringRule(id: "center", version: 1, gauging: .center, boundaryToleranceMM: 0.5)
    public static let catalog: [ScoringRule] = [edgeV1, centerV1]

    public static func lookup(id: String, version: Int) -> ScoringRule? {
        catalog.first { $0.id == id && $0.version == version }
    }
}

/// The scoring state of one observation.
public enum ScoringMark: Hashable, Sendable {
    /// A confirmed impact with a known position.
    case hit(TargetPoint)
    /// A confirmed shot that did not strike the scoring area.
    case miss
    /// A shot known to exist whose position or value has not been settled.
    case unresolved
}

public struct MarkScore: Hashable, Sendable {
    /// Ring value, 0 for a hole outside every ring or a miss, nil when unresolved.
    public let value: Int?
    public let isX: Bool
    /// The hole lies within the rule's tolerance of a ring line.
    public let isAmbiguous: Bool
}

public struct ScoreSummary: Hashable, Sendable {
    public let total: Int
    public let xCount: Int
    public let scored: Int
    public let misses: Int
    public let unresolved: Int
    public let ambiguous: Int
    public let targetCode: String
    public let targetVersion: Int
    public let ruleID: String
    public let ruleVersion: Int
    public let marks: [MarkScore]

    /// False whenever any mark is unresolved: the total is then a lower bound.
    public var isComplete: Bool { unresolved == 0 }
}

public enum Scorer {
    public static func score(
        _ mark: ScoringMark,
        holeDiameterMM: Double,
        target: RingTarget,
        rule: ScoringRule
    ) -> MarkScore {
        switch mark {
        case .unresolved:
            return MarkScore(value: nil, isX: false, isAmbiguous: false)
        case .miss:
            return MarkScore(value: 0, isX: false, isAmbiguous: false)
        case .hit(let p):
            let gauged: Double
            switch rule.gauging {
            case .edge: gauged = max(0, p.magnitude - holeDiameterMM / 2)
            case .center: gauged = p.magnitude
            }
            let value = target.rings.first { gauged <= $0.outerRadiusMM }?.value ?? 0
            let isX = target.xRadiusMM.map { gauged <= $0 } ?? false
            var lines = target.rings.map(\.outerRadiusMM)
            if let x = target.xRadiusMM { lines.append(x) }
            let ambiguous = lines.contains { abs(gauged - $0) <= rule.boundaryToleranceMM }
            return MarkScore(value: value, isX: isX, isAmbiguous: ambiguous)
        }
    }

    public static func score(
        _ marks: [ScoringMark],
        holeDiameterMM: Double,
        target: RingTarget,
        rule: ScoringRule
    ) -> ScoreSummary {
        let scores = marks.map { score($0, holeDiameterMM: holeDiameterMM, target: target, rule: rule) }
        return ScoreSummary(
            total: scores.compactMap(\.value).reduce(0, +),
            xCount: scores.filter(\.isX).count,
            scored: scores.filter { $0.value != nil }.count,
            misses: marks.filter { $0 == .miss }.count,
            unresolved: scores.filter { $0.value == nil }.count,
            ambiguous: scores.filter(\.isAmbiguous).count,
            targetCode: target.code,
            targetVersion: target.version,
            ruleID: rule.id,
            ruleVersion: rule.version,
            marks: scores
        )
    }
}
