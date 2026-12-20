import Foundation
import Observation

/// A mark on a photo, in original image pixels.
public struct Mark: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var position: ImagePoint
    /// Shots in this hole, for overlapping impacts counted by hand. Positions of a hole
    /// with more than one shot are not used for measurement.
    public var count: Int

    public init(id: UUID = UUID(), position: ImagePoint, count: Int = 1) {
        self.id = id
        self.position = position
        self.count = max(1, count)
    }
}

public struct PixelSize: Hashable, Sendable {
    public let width: Double
    public let height: Double
    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

/// How a photo gets its physical scale.
public enum CalibrationMode: Hashable, Sendable {
    /// One of the app's printed templates, from its four registration marks.
    case template(PrintedTemplate, bull: Int)
    /// A plain sheet of known size, from its four corners. Coordinates are centered on the sheet.
    case paper(widthMM: Double, heightMM: Double, name: String)

    public static let letter = CalibrationMode.paper(widthMM: 215.9, heightMM: 279.4, name: "Letter")
    public static let a4 = CalibrationMode.paper(widthMM: 210, heightMM: 297, name: "A4")

    public var title: String {
        switch self {
        case .template(let t, _): "Centroid template \(t.code)"
        case .paper(_, _, let name): "\(name) sheet"
        }
    }

    /// What the user taps, in order.
    public var pointNames: [String] {
        switch self {
        case .template: ["top-left mark", "top-right mark", "bottom-right mark", "bottom-left mark"]
        case .paper: ["top-left corner", "top-right corner", "bottom-right corner", "bottom-left corner"]
        }
    }
}

/// Placing the four reference points for a calibration.
public struct CalibrationDraft: Hashable, Sendable {
    public var mode: CalibrationMode
    public private(set) var points: [ImagePoint] = []

    public init(mode: CalibrationMode, points: [ImagePoint] = []) {
        self.mode = mode
        self.points = Array(points.prefix(4))
    }

    public var isComplete: Bool { points.count == 4 }

    public var prompt: String {
        isComplete ? "Calibration ready" : "Tap the \(mode.pointNames[points.count])"
    }

    public mutating func place(_ p: ImagePoint) {
        if points.count < 4 { points.append(p) }
    }

    public mutating func move(_ index: Int, to p: ImagePoint) {
        if points.indices.contains(index) { points[index] = p }
    }

    public mutating func removeLast() {
        if !points.isEmpty { points.removeLast() }
    }

    /// Image pixels to target millimeters. Nil until four non-degenerate points are placed.
    public var homography: Homography? {
        guard isComplete else { return nil }
        switch mode {
        case .template(let t, let bull):
            return t.calibration(markPixels: points, bull: bull)
        case .paper(let w, let h, _):
            let corners = [TargetPoint(x: -w / 2, y: h / 2), TargetPoint(x: w / 2, y: h / 2),
                           TargetPoint(x: w / 2, y: -h / 2), TargetPoint(x: -w / 2, y: -h / 2)]
            return Homography(from: points, to: corners)
        }
    }

    public var transform: CaptureTransform? {
        guard let h = homography else { return nil }
        var t = CaptureTransform(referencePoints: points, calibration: h)
        if case .template(let template, _) = mode {
            t.templateCode = template.code
            t.templateVersion = template.version
        }
        return t
    }
}

/// Marking one group on one photo: numbered marks with undo, manual counts for overlaps,
/// confirmed misses, calibration, and a live preview of measurements and score.
@MainActor
@Observable
public final class MarkingModel {
    public let app: AppModel
    public let group: ShotGroup
    public let capture: Capture
    public let imageSize: PixelSize?

    public private(set) var marks: [Mark] = []
    public private(set) var misses = 0
    public var selection: Mark.ID?
    public var calibration: CalibrationDraft?
    /// Hole diameter for edge gauging, prefilled from the firearm's chambering.
    public var holeDiameterMM: Double?
    public var expectedShots: Int?
    /// The accepted analysis these marks were loaded from, if correcting.
    public private(set) var basedOn: AnalysisID?

    private var undoStack: [(marks: [Mark], misses: Int)] = []
    private var redoStack: [(marks: [Mark], misses: Int)] = []

    public init(app: AppModel, group: ShotGroup, capture: Capture, imageSize: PixelSize?) {
        self.app = app
        self.group = group
        self.capture = capture
        self.imageSize = imageSize
        expectedShots = group.expectedShots
        holeDiameterMM = HoleSize.guess(chambering: app.firearm(group.firearmID)?.chambering)
        if let t = capture.transform, let points = t.referencePoints, points.count == 4 {
            if let code = t.templateCode, let version = t.templateVersion,
               let template = PrintedTemplate.catalog.first(where: { $0.code == code && $0.version == version }) {
                calibration = CalibrationDraft(mode: .template(template, bull: 0), points: points)
            } else if let h = t.calibration, let mode = Self.paperMode(matching: h, points: points) {
                calibration = CalibrationDraft(mode: mode, points: points)
            }
        }
        loadAccepted()
    }

    private static func paperMode(matching h: Homography, points: [ImagePoint]) -> CalibrationMode? {
        for mode in [CalibrationMode.letter, .a4] {
            if CalibrationDraft(mode: mode, points: points).homography == h { return mode }
        }
        guard let tl = h.apply(points[0]), let br = h.apply(points[2]) else { return nil }
        return .paper(widthMM: abs(br.x - tl.x), heightMM: abs(tl.y - br.y), name: "Custom")
    }

    /// Loads the marks to continue from: a draft saved for later if it is newer than the
    /// accepted result, otherwise the accepted result itself. Corrections are saved as a
    /// new analysis based on the accepted one.
    private func loadAccepted() {
        let all = app.read { try $0.analyses(group: group.id) } ?? []
        let accepted = all.first { $0.state == .accepted }
        basedOn = accepted?.id
        let drafts = all.filter { $0.state == .candidate && $0.captureID == capture.id && $0.createdAt >= (accepted?.createdAt ?? .distantPast) }
        guard let source = drafts.last ?? accepted.flatMap({ $0.captureID == capture.id || $0.captureID == nil ? $0 : nil }) else { return }
        let observations = (app.read { try $0.observations(analysis: source.id) } ?? []).filter { $0.review != .rejected }
        marks = observations.filter { $0.kind == .hit }.compactMap { o in o.image.map { Mark(position: $0, count: o.count) } }
        misses = observations.filter { $0.kind == .miss }.map(\.count).reduce(0, +)
        if let d = source.holeDiameterMM ?? accepted?.holeDiameterMM { holeDiameterMM = d }
    }

    // MARK: Editing

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    private func edit(_ change: () -> Void) {
        undoStack.append((marks, misses))
        redoStack.removeAll()
        change()
    }

    public func undo() {
        guard let last = undoStack.popLast() else { return }
        redoStack.append((marks, misses))
        (marks, misses) = last
        if let s = selection, !marks.contains(where: { $0.id == s }) { selection = nil }
    }

    public func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append((marks, misses))
        (marks, misses) = next
    }

    @discardableResult
    public func add(at p: ImagePoint) -> Mark {
        let m = Mark(position: clamp(p))
        edit { marks.append(m) }
        selection = m.id
        return m
    }

    public func move(_ id: Mark.ID, to p: ImagePoint) {
        guard let i = marks.firstIndex(where: { $0.id == id }) else { return }
        edit { marks[i].position = clamp(p) }
    }

    /// Moves a mark by a few pixels: the button alternative to dragging.
    public func nudge(_ id: Mark.ID, dx: Double, dy: Double) {
        guard let m = marks.first(where: { $0.id == id }) else { return }
        move(id, to: ImagePoint(x: m.position.x + dx, y: m.position.y + dy))
    }

    public func remove(_ id: Mark.ID) {
        edit { marks.removeAll { $0.id == id } }
        if selection == id { selection = nil }
    }

    public func setCount(_ id: Mark.ID, _ count: Int) {
        guard let i = marks.firstIndex(where: { $0.id == id }), count >= 1, marks[i].count != count else { return }
        edit { marks[i].count = count }
    }

    public func setMisses(_ n: Int) {
        guard n >= 0, n != misses else { return }
        edit { misses = n }
    }

    private func clamp(_ p: ImagePoint) -> ImagePoint {
        guard let s = imageSize else { return p }
        return ImagePoint(x: min(max(0, p.x), s.width), y: min(max(0, p.y), s.height))
    }

    /// The nearest mark within `radius` pixels, for hit-testing taps.
    public func mark(near p: ImagePoint, radius: Double) -> Mark? {
        marks
            .map { ($0, hypot($0.position.x - p.x, $0.position.y - p.y)) }
            .filter { $0.1 <= radius }
            .min { $0.1 < $1.1 }?.0
    }

    public func number(of id: Mark.ID) -> Int? {
        marks.firstIndex { $0.id == id }.map { $0 + 1 }
    }

    // MARK: Calibration

    public func beginCalibration(_ mode: CalibrationMode) {
        calibration = CalibrationDraft(mode: mode)
    }

    /// Saves a complete calibration on the capture. Stored as a reversible transform; the
    /// original photo is untouched.
    @discardableResult
    public func saveCalibration() -> Bool {
        guard let t = calibration?.transform else { return false }
        return app.perform { try $0.setTransform(capture.id, t) } != nil
    }

    public func clearCalibration() {
        calibration = nil
        app.perform { try $0.setTransform(capture.id, nil) }
    }

    public var homography: Homography? { calibration?.homography }
    public var isCalibrated: Bool { homography != nil }

    public var template: PrintedTemplate? {
        if case .template(let t, _)? = calibration?.mode { return t }
        return nil
    }

    // MARK: Preview

    public var shotCount: Int { marks.map(\.count).reduce(0, +) + misses }

    /// Shots found minus shots expected, when the user gave a count and they differ.
    public var discrepancy: Int? {
        guard let expectedShots, expectedShots != shotCount else { return nil }
        return shotCount - expectedShots
    }

    public func target(of mark: Mark) -> TargetPoint? {
        homography?.apply(mark.position)
    }

    public var drafts: [ObservationDraft] {
        let h = homography
        let hits = marks.map { m in
            ObservationDraft(kind: .hit, image: m.position, target: m.count == 1 ? h?.apply(m.position) : nil, review: .confirmed, count: m.count)
        }
        let missDraft = misses > 0 ? [ObservationDraft(kind: .miss, review: .confirmed, count: misses)] : []
        return hits + missDraft
    }

    private var previewObservations: [ShotObservation] {
        let id = AnalysisID()
        return drafts.map {
            ShotObservation(analysisID: id, kind: $0.kind, image: $0.image, target: $0.target, review: $0.review, count: $0.count)
        }
    }

    /// Measurements as they would be saved. Physical values appear only once calibrated.
    public var evaluation: GroupEvaluation {
        GroupEvaluation(observations: previewObservations, expectedShots: expectedShots, reference: group.aimPoint ?? .zero)
    }

    public var score: ScoreSummary? {
        guard let t = template else { return nil }
        return Scorer.score(GroupEvaluation.scoringMarks(previewObservations), holeDiameterMM: holeDiameterMM ?? 0, target: t.bull, rule: .edgeV1)
    }

    // MARK: Saving

    /// Saves the marks as the group's accepted result. If another result was accepted
    /// meanwhile, both are kept and the error explains the choice.
    @discardableResult
    public func accept() -> Bool {
        let t = template
        let rule: ScoringRule? = t == nil ? nil : .edgeV1
        let drafts = self.drafts
        let base = basedOn
        let diameter = holeDiameterMM
        var updated = group
        updated.expectedShots = expectedShots
        let ok = app.perform { store in
            if self.isCalibrated, let transform = self.calibration?.transform { try store.setTransform(self.capture.id, transform) }
            try store.updateGroupDetails(updated)
            let a = try store.addAnalysis(group: self.group.id, capture: self.capture.id, target: t?.bull, rule: rule,
                                          holeDiameterMM: t == nil ? nil : diameter, basedOn: base, observations: drafts)
            try store.accept(a.id, replacing: base)
            try store.setReview(self.capture.id, .reviewed)
            return a.id
        }
        if let ok { basedOn = ok }
        return ok != nil
    }

    /// Keeps the photo for later. Marks placed so far are kept as an unaccepted candidate.
    public func saveForLater() {
        let drafts = self.drafts
        app.perform { store in
            if !drafts.isEmpty {
                try store.addAnalysis(group: self.group.id, capture: self.capture.id, basedOn: self.basedOn, observations: drafts.map {
                    var d = $0
                    d.review = .proposed
                    return d
                })
            }
            try store.setReview(self.capture.id, .deferred)
            try store.setGroupStatus(self.group.id, .deferred)
        }
    }
}
