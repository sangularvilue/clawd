import CentroidMeasure
import Foundation

public enum SessionKind: String, Hashable, Codable, Sendable, CaseIterable {
    case practice, match, other
}

public struct Session: Identifiable, Hashable, Codable, Sendable {
    public let id: SessionID
    public var startedAt: Date
    public var endedAt: Date?
    public var timeZoneID: String
    /// Left blank unless the user chooses one. Never read from device location.
    public var venue: String?
    public var kind: SessionKind
    public var notes: String?
    public let createdAt: Date

    public init(
        id: SessionID = SessionID(),
        startedAt: Date,
        endedAt: Date? = nil,
        timeZoneID: String = TimeZone.current.identifier,
        venue: String? = nil,
        kind: SessionKind = .practice,
        notes: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.timeZoneID = timeZoneID
        self.venue = venue
        self.kind = kind
        self.notes = notes
        self.createdAt = createdAt
    }
}

/// One physical piece of paper. It can hold several bulls and appear in several photos.
public struct Sheet: Identifiable, Hashable, Codable, Sendable {
    public let id: SheetID
    public let sessionID: SessionID
    public var templateCode: String?
    public var templateVersion: Int?
    public var label: String?
    public let createdAt: Date

    public init(id: SheetID = SheetID(), sessionID: SessionID, templateCode: String? = nil, templateVersion: Int? = nil, label: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.sessionID = sessionID
        self.templateCode = templateCode
        self.templateVersion = templateVersion
        self.label = label
        self.createdAt = createdAt
    }
}

public struct Bull: Identifiable, Hashable, Codable, Sendable {
    public let id: BullID
    public let sheetID: SheetID
    public let index: Int
    public var label: String?

    public init(id: BullID = BullID(), sheetID: SheetID, index: Int, label: String? = nil) {
        self.id = id
        self.sheetID = sheetID
        self.index = index
        self.label = label
    }
}

/// Which equipment a group was shot with.
public enum SetupReference: Hashable, Codable, Sendable {
    case revision(SetupRevisionID)
    /// Not recorded, or capture times missing or contradictory.
    case unknown
    /// Shots from more than one setup that cannot be separated.
    case mixed

    public var revisionID: SetupRevisionID? {
        if case .revision(let id) = self { return id }
        return nil
    }

    /// Unknown and mixed groups stay out of single-setup comparisons.
    public var isSingleSetup: Bool { revisionID != nil }
}

public enum GroupStatus: String, Hashable, Codable, Sendable {
    /// Being shot.
    case open
    /// Photographed, waiting for review.
    case awaitingReview
    /// Review postponed by the user. Valid indefinitely.
    case deferred
    case reviewed
}

/// A scored group. It owns its equipment reference; the session only supplies defaults.
public struct ShotGroup: Identifiable, Hashable, Codable, Sendable {
    public let id: GroupID
    public let sessionID: SessionID
    public var bullID: BullID?
    public var firearmID: FirearmID?
    /// The firearm's display name when the group was recorded. Renaming the firearm
    /// later changes the gallery, not this scorecard.
    public var firearmLabel: String?
    public var setup: SetupReference
    public var distance: ShootingDistance?
    public var ammunition: String?
    /// Shots the user says were fired at this group, when known.
    public var expectedShots: Int?
    /// Slow, timed or rapid fire, or the shooter's own label.
    public var fireType: FireType?
    /// The string's time limit in seconds, when the course of fire has one.
    public var timeLimit: TimeInterval?
    /// The chosen aim point, kept apart from the printed scoring center.
    public var aimPoint: TargetPoint?
    public var status: GroupStatus
    /// When the group was shot or first photographed. Setup lookups use this time.
    public var startedAt: Date
    public let createdAt: Date
    public var notes: String?

    public init(
        id: GroupID = GroupID(),
        sessionID: SessionID,
        bullID: BullID? = nil,
        firearmID: FirearmID?,
        firearmLabel: String? = nil,
        setup: SetupReference,
        distance: ShootingDistance?,
        ammunition: String? = nil,
        expectedShots: Int? = nil,
        fireType: FireType? = nil,
        timeLimit: TimeInterval? = nil,
        aimPoint: TargetPoint? = nil,
        status: GroupStatus = .open,
        startedAt: Date,
        createdAt: Date = Date(),
        notes: String? = nil
    ) {
        self.id = id
        self.sessionID = sessionID
        self.bullID = bullID
        self.firearmID = firearmID
        self.firearmLabel = firearmLabel
        self.setup = setup
        self.distance = distance
        self.ammunition = ammunition
        self.expectedShots = expectedShots
        self.fireType = fireType
        self.timeLimit = timeLimit
        self.aimPoint = aimPoint
        self.status = status
        self.startedAt = startedAt
        self.createdAt = createdAt
        self.notes = notes
    }
}

public enum CaptureSource: String, Hashable, Codable, Sendable {
    case camera, photos, batchImport = "batch-import"
}

public enum CaptureReview: String, Hashable, Codable, Sendable {
    case unreviewed, deferred, reviewed
}

/// The reversible geometry applied to a photo. The original file is never altered.
public struct CaptureTransform: Hashable, Codable, Sendable {
    public var quarterTurns: Int
    /// Crop polygon in original image pixels.
    public var crop: [ImagePoint]?
    /// Page corners or registration marks as placed, in original image pixels.
    public var referencePoints: [ImagePoint]?
    public var templateCode: String?
    public var templateVersion: Int?
    /// Present only once the photo is calibrated; physical measurements need it.
    public var calibration: Homography?

    public init(quarterTurns: Int = 0, crop: [ImagePoint]? = nil, referencePoints: [ImagePoint]? = nil, templateCode: String? = nil, templateVersion: Int? = nil, calibration: Homography? = nil) {
        self.quarterTurns = quarterTurns
        self.crop = crop
        self.referencePoints = referencePoints
        self.templateCode = templateCode
        self.templateVersion = templateVersion
        self.calibration = calibration
    }
}

/// A photograph of a sheet. One capture can serve several groups and one group can
/// span several captures.
public struct Capture: Identifiable, Hashable, Codable, Sendable {
    public let id: CaptureID
    public let mediaID: MediaID
    public var sessionID: SessionID?
    public var sheetID: SheetID?
    /// When the photo was taken, if known. Kept apart from import and review time.
    public var capturedAt: Date?
    public let importedAt: Date
    public var reviewedAt: Date?
    public let source: CaptureSource
    /// Set when the file is byte-identical to an earlier capture. Kept for review.
    public var duplicateOf: CaptureID?
    public var review: CaptureReview
    public var transform: CaptureTransform?

    public init(id: CaptureID = CaptureID(), mediaID: MediaID, sessionID: SessionID? = nil, sheetID: SheetID? = nil, capturedAt: Date?, importedAt: Date = Date(), reviewedAt: Date? = nil, source: CaptureSource, duplicateOf: CaptureID? = nil, review: CaptureReview = .unreviewed, transform: CaptureTransform? = nil) {
        self.id = id
        self.mediaID = mediaID
        self.sessionID = sessionID
        self.sheetID = sheetID
        self.capturedAt = capturedAt
        self.importedAt = importedAt
        self.reviewedAt = reviewedAt
        self.source = source
        self.duplicateOf = duplicateOf
        self.review = review
        self.transform = transform
    }
}

public enum AnalysisState: String, Hashable, Codable, Sendable {
    /// Proposed by a detector, a reanalysis or a concurrent edit. Never shown as the result until accepted.
    case candidate
    case accepted
    /// Replaced by a later accepted analysis. Kept.
    case superseded
}

/// One set of observations for a group: the detector's proposal plus human review.
public struct Analysis: Identifiable, Hashable, Codable, Sendable {
    public let id: AnalysisID
    public let groupID: GroupID
    public let captureID: CaptureID?
    /// "manual" or the detector name.
    public let algorithm: String
    public let algorithmVersion: String
    public let targetCode: String?
    public let targetVersion: Int?
    public let ruleID: String?
    public let ruleVersion: Int?
    /// Diameter of the holes, for edge gauging.
    public let holeDiameterMM: Double?
    public var state: AnalysisState
    /// The accepted analysis this one was derived from, if any.
    public let basedOn: AnalysisID?
    public let createdAt: Date
    public var acceptedAt: Date?

    public init(id: AnalysisID = AnalysisID(), groupID: GroupID, captureID: CaptureID?, algorithm: String, algorithmVersion: String, targetCode: String? = nil, targetVersion: Int? = nil, ruleID: String? = nil, ruleVersion: Int? = nil, holeDiameterMM: Double? = nil, state: AnalysisState = .candidate, basedOn: AnalysisID? = nil, createdAt: Date = Date(), acceptedAt: Date? = nil) {
        self.id = id
        self.groupID = groupID
        self.captureID = captureID
        self.algorithm = algorithm
        self.algorithmVersion = algorithmVersion
        self.targetCode = targetCode
        self.targetVersion = targetVersion
        self.ruleID = ruleID
        self.ruleVersion = ruleVersion
        self.holeDiameterMM = holeDiameterMM
        self.state = state
        self.basedOn = basedOn
        self.createdAt = createdAt
        self.acceptedAt = acceptedAt
    }
}

public enum ObservationKind: String, Hashable, Codable, Sendable {
    /// An impact on the paper. Its position may or may not be known.
    case hit
    /// A shot confirmed to have missed the scoring area.
    case miss
}

public enum ObservationReview: String, Hashable, Codable, Sendable {
    case proposed, confirmed, rejected
}

public struct ShotObservation: Identifiable, Hashable, Codable, Sendable {
    public let id: ObservationID
    public let analysisID: AnalysisID
    public let kind: ObservationKind
    /// Position in the source photo. Nil for an impact counted but not located.
    public let image: ImagePoint?
    /// Position on the target. Nil until the photo is calibrated; never invented. For a
    /// hole holding several shots it is the hole's center, which is not measured.
    public let target: TargetPoint?
    /// A detector's confidence, 0 to 1. Nil for marks placed or moved by a person.
    public let confidence: Double?
    public let review: ObservationReview
    /// Shots represented by this mark, for overlapping impacts.
    public let count: Int
    /// The observation this one continues: the detector proposal it confirms or turns
    /// down, the mark in an earlier result it corrects, or the same impact in an earlier
    /// photo of the sheet.
    public let priorObservationID: ObservationID?

    public init(id: ObservationID = ObservationID(), analysisID: AnalysisID, kind: ObservationKind = .hit, image: ImagePoint? = nil, target: TargetPoint? = nil, confidence: Double? = nil, review: ObservationReview, count: Int = 1, priorObservationID: ObservationID? = nil) {
        self.id = id
        self.analysisID = analysisID
        self.kind = kind
        self.image = image
        self.target = target
        self.confidence = confidence
        self.review = review
        self.count = max(1, count)
        self.priorObservationID = priorObservationID
    }
}

/// What a group's accepted observations establish, with incomplete data labeled.
public struct GroupEvaluation: Equatable, Sendable {
    /// Confirmed impacts with a target position.
    public let located: Int
    /// Confirmed impacts without a usable position (overlaps counted by hand, or an
    /// uncalibrated photo).
    public let unlocated: Int
    public let confirmedMisses: Int
    /// Marks still awaiting review.
    public let pending: Int
    public let expectedShots: Int?
    /// Measurements over located impacts. Nil when nothing is located or the photo is uncalibrated.
    public let metrics: GroupMetrics?
    public let needsCalibration: Bool

    public var confirmedShots: Int { located + unlocated + confirmedMisses }

    /// The shot count the user gave disagrees with what was confirmed. Kept for review.
    public var countDiscrepancy: Int? {
        guard let expectedShots, expectedShots != confirmedShots else { return nil }
        return confirmedShots - expectedShots
    }

    public var isIncomplete: Bool { unlocated > 0 || pending > 0 || countDiscrepancy != nil }

    public init(observations: [ShotObservation], expectedShots: Int?, reference: TargetPoint = .zero) {
        let confirmed = observations.filter { $0.review == .confirmed }
        let hits = confirmed.filter { $0.kind == .hit }
        var points: [TargetPoint] = []
        var unlocated = 0
        var uncalibrated = false
        for hit in hits {
            if let t = hit.target, hit.count == 1 {
                points.append(t)
            } else {
                unlocated += hit.count
                if hit.image != nil && hit.target == nil { uncalibrated = true }
            }
        }
        located = points.count
        self.unlocated = unlocated
        confirmedMisses = confirmed.filter { $0.kind == .miss }.map(\.count).reduce(0, +)
        pending = observations.filter { $0.review == .proposed }.map(\.count).reduce(0, +)
        self.expectedShots = expectedShots
        metrics = points.isEmpty ? nil : GroupMetrics(impacts: points, reference: reference)
        needsCalibration = uncalibrated
    }

    /// Scoring marks for the accepted observations: located hits score, the rest are
    /// unresolved or misses. Proposed marks are left out until reviewed.
    public static func scoringMarks(_ observations: [ShotObservation]) -> [ScoringMark] {
        observations.filter { $0.review == .confirmed }.flatMap { o -> [ScoringMark] in
            switch o.kind {
            case .miss: return Array(repeating: .miss, count: o.count)
            case .hit:
                if let t = o.target, o.count == 1 { return [.hit(t)] }
                return Array(repeating: .unresolved, count: o.count)
            }
        }
    }
}
