import Foundation

public enum CountQuality: String, Hashable, Codable, Sendable {
    case exact, estimated, unknown
}

public enum UsageSource: String, Hashable, Codable, Sendable {
    /// Rounds fired at one scored group. At most one entry per group.
    case group
    /// A block of rounds fired without a scored target.
    case unscored
    /// The confirmed difference between a session total and its other entries.
    case sessionResidual = "session-residual"
    /// The user's estimate of use before records began. Never counted as recorded.
    case priorEstimate = "prior-estimate"
}

/// Rounds fired, stored once. Photographs, detected holes and rescoring never create
/// usage: only the user's own count does.
public struct UsageEntry: Identifiable, Hashable, Codable, Sendable {
    public let id: UsageEntryID
    public let firearmID: FirearmID
    public var sessionID: SessionID?
    public var groupID: GroupID?
    public var setupRevisionID: SetupRevisionID?
    public let source: UsageSource
    /// Nil exactly when `quality` is `.unknown`.
    public var rounds: Int?
    public var quality: CountQuality
    public var time: RecordedTime
    public var notes: String?
    public let createdAt: Date

    public init(id: UsageEntryID = UsageEntryID(), firearmID: FirearmID, sessionID: SessionID? = nil, groupID: GroupID? = nil, setupRevisionID: SetupRevisionID? = nil, source: UsageSource, rounds: Int?, quality: CountQuality? = nil, time: RecordedTime, notes: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.firearmID = firearmID
        self.sessionID = sessionID
        self.groupID = groupID
        self.setupRevisionID = setupRevisionID
        self.source = source
        self.rounds = rounds
        self.quality = rounds == nil ? .unknown : (quality == .unknown ? .exact : quality ?? .exact)
        self.time = time
        self.notes = notes
        self.createdAt = createdAt
    }
}

/// A round count that keeps exact, estimated and unknown contributions apart.
public struct RoundCount: Hashable, Sendable {
    public var exact: Int
    public var estimated: Int
    /// Entries whose count is unknown. Any of these makes the total a lower bound.
    public var unknownEntries: Int

    public init(exact: Int = 0, estimated: Int = 0, unknownEntries: Int = 0) {
        self.exact = exact
        self.estimated = estimated
        self.unknownEntries = unknownEntries
    }

    public init<S: Sequence>(_ entries: S) where S.Element == UsageEntry {
        self.init()
        for e in entries {
            switch e.quality {
            case .exact: exact += e.rounds ?? 0
            case .estimated: estimated += e.rounds ?? 0
            case .unknown: unknownEntries += 1
            }
        }
    }

    public var total: Int { exact + estimated }
    public var isLowerBound: Bool { unknownEntries > 0 }

    /// "80 recorded", "about 130 recorded", "at least 80 recorded".
    public var recordedDescription: String {
        var text = "\(total) recorded"
        if estimated > 0 { text = "about " + text }
        if isLowerBound { text = "at least " + text }
        return text
    }
}

public enum UsageLedger {
    /// Recorded use. Prior estimates are reported separately and never added here,
    /// so a used firearm is never implied to have started at zero.
    public static func recorded(_ entries: [UsageEntry], firearm: FirearmID) -> RoundCount {
        RoundCount(entries.filter { $0.firearmID == firearm && $0.source != .priorEstimate })
    }

    public static func priorEstimate(_ entries: [UsageEntry], firearm: FirearmID) -> RoundCount? {
        let prior = entries.filter { $0.firearmID == firearm && $0.source == .priorEstimate }
        return prior.isEmpty ? nil : RoundCount(prior)
    }

    /// Compares a session total the user states for one firearm with the entries already recorded.
    public static func reconcile(sessionTotal: Int, entries: [UsageEntry]) -> Reconciliation {
        let counted = RoundCount(entries)
        let difference = sessionTotal - counted.total
        if difference > 0 {
            return .residual(difference, hasUnknownEntries: counted.isLowerBound)
        }
        if difference < 0 { return .totalBelowEntries(by: -difference) }
        return .balanced
    }
}

public enum Reconciliation: Hashable, Sendable {
    case balanced
    /// More rounds were fired than recorded. Offer an unscored entry for this many,
    /// created only once the user confirms it.
    case residual(Int, hasUnknownEntries: Bool)
    /// The stated total is smaller than the entries. Ask the user which is wrong;
    /// nothing is changed automatically.
    case totalBelowEntries(by: Int)
}
