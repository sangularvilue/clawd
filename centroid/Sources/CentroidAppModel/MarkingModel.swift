import Foundation
import Observation

/// A mark on a photo, in original image pixels.
public struct Mark: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var position: ImagePoint
    /// Shots in this hole, for overlapping impacts counted by hand. Positions of a hole
    /// with more than one shot are not used for measurement.
    public var count: Int
    /// Proposed by the hole detector and not yet looked at. Accepting the result confirms
    /// clear suggestions; ones that need a decision must be confirmed or removed first.
    public var isSuggested: Bool
    /// The detector's confidence, 0 to 1. Cleared once a person moves the mark.
    public var confidence: Double?
    /// The stored observation this mark continues: the detector's proposal, or the mark in
    /// the result being corrected. Saved results link back to it.
    public var origin: ObservationID?
    /// Why the detector was unsure, while the suggestion waits for a decision.
    public var concern: String?

    public init(id: UUID = UUID(), position: ImagePoint, count: Int = 1, isSuggested: Bool = false,
                confidence: Double? = nil, origin: ObservationID? = nil, concern: String? = nil) {
        self.id = id
        self.position = position
        self.count = max(1, count)
        self.isSuggested = isSuggested
        self.confidence = confidence
        self.origin = origin
        self.concern = concern
    }

    /// A suggestion a person has to confirm or remove before the result can be accepted:
    /// an overlap, an odd shape or a faint hole.
    public var needsDecision: Bool { isSuggested && concern != nil }

    mutating func confirm() {
        isSuggested = false
        concern = nil
    }
}

/// A proposed hole a person turned down. Kept so the saved result records the decision
/// and a later search doesn't propose the same spot again.
public struct Rejection: Hashable, Sendable {
    public let origin: ObservationID
    public let position: ImagePoint
    public let count: Int
}

/// One run of the hole detector over this photo, stored as a candidate analysis.
public struct DetectionRun: Hashable, Sendable {
    public let analysisID: AnalysisID
    public let algorithm: String
    public let version: String
    /// Holes the detector proposed, before skipping ones already marked or turned down.
    public let proposed: Int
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
    /// Detector proposals turned down so far.
    public private(set) var rejections: [Rejection] = []
    /// The latest detector run on this photo, if any.
    public private(set) var detection: DetectionRun?
    public private(set) var isDetecting = false
    public private(set) var isLocating = false
    /// The calibration came from finding the template's marks, not from taps. Worth a look.
    public private(set) var calibrationWasFound = false

    private struct Snapshot {
        var marks: [Mark]
        var misses: Int
        var rejections: [Rejection]
    }

    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []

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
    /// accepted result, otherwise the accepted result itself, otherwise the latest detector
    /// run's proposals. Corrections are saved as a new analysis based on the accepted one.
    private func loadAccepted() {
        let all = app.read { try $0.analyses(group: group.id) } ?? []
        let accepted = all.first { $0.state == .accepted }
        basedOn = accepted?.id
        let since = accepted?.createdAt ?? .distantPast
        let newer = all.filter { $0.state == .candidate && $0.captureID == capture.id && $0.createdAt >= since }
        let runs = all.filter { $0.state == .candidate && $0.captureID == capture.id && $0.algorithm != Self.manual }
        let ownAccepted = accepted.flatMap { $0.captureID == capture.id || $0.captureID == nil ? $0 : nil }

        if let run = runs.last {
            let count = app.read { try $0.observations(analysis: run.id).count } ?? 0
            detection = DetectionRun(analysisID: run.id, algorithm: run.algorithm, version: run.algorithmVersion, proposed: count)
        }
        guard let source = newer.last(where: { $0.algorithm == Self.manual }) ?? ownAccepted
                ?? newer.last(where: { $0.algorithm != Self.manual }) else { return }
        let observations = app.read { try $0.observations(analysis: source.id) } ?? []
        let isDetector = source.algorithm != Self.manual
        let isDraft = source.state == .candidate && !isDetector
        for o in observations where o.kind == .hit {
            guard let image = o.image else { continue }
            if o.review == .rejected {
                rejections.append(Rejection(origin: o.priorObservationID ?? o.id, position: image, count: o.count))
                continue
            }
            // A proposal is a suggestion when it traces back to a detector. Older drafts
            // saved every manual mark as proposed, with no link.
            let suggested = o.review == .proposed && (isDetector || o.priorObservationID != nil)
            let needsDecision = suggested && DetectedHole.needsDecision(count: o.count, confidence: o.confidence)
            marks.append(Mark(
                position: image, count: o.count, isSuggested: suggested, confidence: o.confidence,
                origin: isDraft ? o.priorObservationID : o.id,
                concern: needsDecision ? (o.count > 1 ? "About \(o.count) shots through one hole" : "Faint or irregular") : nil
            ))
        }
        misses = observations.filter { $0.kind == .miss && $0.review != .rejected }.map(\.count).reduce(0, +)
        if let d = source.holeDiameterMM ?? accepted?.holeDiameterMM { holeDiameterMM = d }
    }

    static let manual = "manual"

    // MARK: Editing

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    private var snapshot: Snapshot { Snapshot(marks: marks, misses: misses, rejections: rejections) }

    private func restore(_ s: Snapshot) {
        marks = s.marks
        misses = s.misses
        rejections = s.rejections
        if let id = selection, !marks.contains(where: { $0.id == id }) { selection = nil }
    }

    private func edit(_ change: () -> Void) {
        undoStack.append(snapshot)
        redoStack.removeAll()
        change()
    }

    public func undo() {
        guard let last = undoStack.popLast() else { return }
        redoStack.append(snapshot)
        restore(last)
    }

    public func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(snapshot)
        restore(next)
    }

    @discardableResult
    public func add(at p: ImagePoint) -> Mark {
        let m = Mark(position: clamp(p))
        edit { marks.append(m) }
        selection = m.id
        return m
    }

    /// Moving a suggestion confirms it: the position is now the person's.
    public func move(_ id: Mark.ID, to p: ImagePoint) {
        guard let i = marks.firstIndex(where: { $0.id == id }) else { return }
        edit {
            marks[i].position = clamp(p)
            marks[i].confidence = nil
            marks[i].confirm()
        }
    }

    /// Moves a mark by a few pixels: the button alternative to dragging.
    public func nudge(_ id: Mark.ID, dx: Double, dy: Double) {
        guard let m = marks.first(where: { $0.id == id }) else { return }
        move(id, to: ImagePoint(x: m.position.x + dx, y: m.position.y + dy))
    }

    /// Removes a mark. A detector proposal that is removed is kept as turned down.
    public func remove(_ id: Mark.ID) {
        guard let m = marks.first(where: { $0.id == id }) else { return }
        edit {
            marks.removeAll { $0.id == id }
            if let origin = m.origin, m.isSuggested || m.confidence != nil {
                rejections.append(Rejection(origin: origin, position: m.position, count: m.count))
            }
        }
        if selection == id { selection = nil }
    }

    /// Setting a suggestion's shot count confirms it.
    public func setCount(_ id: Mark.ID, _ count: Int) {
        guard let i = marks.firstIndex(where: { $0.id == id }), count >= 1, marks[i].count != count || marks[i].isSuggested else { return }
        edit {
            marks[i].count = count
            marks[i].confirm()
        }
    }

    public func setMisses(_ n: Int) {
        guard n >= 0, n != misses else { return }
        edit { misses = n }
    }

    /// Keeps a suggestion as it is.
    public func confirm(_ id: Mark.ID) {
        guard let i = marks.firstIndex(where: { $0.id == id }), marks[i].isSuggested else { return }
        edit { marks[i].confirm() }
    }

    /// Confirms every suggestion the detector was clear about. Ones that need a decision
    /// are left for the person. Returns how many were confirmed.
    @discardableResult
    public func confirmClearSuggestions() -> Int {
        let clear = marks.indices.filter { marks[$0].isSuggested && !marks[$0].needsDecision }
        guard !clear.isEmpty else { return 0 }
        edit { for i in clear { marks[i].confirm() } }
        return clear.count
    }

    /// Suggestions not yet looked at.
    public var suggestionCount: Int { marks.filter(\.isSuggested).count }

    /// Suggestions that must be confirmed or removed before accepting.
    public var undecidedCount: Int { marks.filter(\.needsDecision).count }

    /// The next suggestion that needs a decision, for stepping through them.
    public var nextUndecided: Mark? {
        let undecided = marks.filter(\.needsDecision)
        guard let s = selection, let i = undecided.firstIndex(where: { $0.id == s }) else { return undecided.first }
        return undecided[(i + 1) % undecided.count]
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
        calibrationWasFound = false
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
        calibrationWasFound = false
        app.perform { try $0.setTransform(capture.id, nil) }
    }

    public var homography: Homography? { calibration?.homography }
    public var isCalibrated: Bool { homography != nil }

    public var template: PrintedTemplate? {
        if case .template(let t, _)? = calibration?.mode { return t }
        return nil
    }

    // MARK: Finding the template and the holes

    /// Looks for a printed template's four registration marks and calibrates from them,
    /// when the photo has no calibration yet. `imageScale` is original photo pixels per
    /// pixel of `image`. The marks are shown so the person can check or redo them.
    @discardableResult
    public func locateTemplate(in image: GrayImage, imageScale: Double) async -> Bool {
        guard calibration == nil, !isLocating else { return false }
        isLocating = true
        defer { isLocating = false }
        let match = await Task.detached(priority: .userInitiated) {
            TemplateLocator.locate(in: image, imageScale: imageScale)
        }.value
        // The person may have started calibrating by hand meanwhile.
        guard calibration == nil, let match else { return false }
        calibration = CalibrationDraft(mode: .template(match.template, bull: 0), points: match.markPixels)
        calibrationWasFound = true
        saveCalibration()
        return true
    }

    /// Why holes can't be looked for yet, or nil when they can.
    public var detectionBlocker: String? {
        if !isCalibrated { return "Calibrate first, so the search knows the target's scale." }
        if (holeDiameterMM ?? 0) <= 0 { return "Enter the hole diameter first." }
        return nil
    }

    /// What the detector should search: the bull of a printed template, or a plain sheet.
    public func holeSearch(imageScale: Double) -> HoleSearch? {
        guard let h = homography, let d = holeDiameterMM, d > 0, let mode = calibration?.mode else { return nil }
        switch mode {
        case .template(let t, let bull):
            return .template(t, bull: bull, calibration: h, imageScale: imageScale, holeDiameterMM: d)
        case .paper(let w, let height, _):
            return .sheet(widthMM: w, heightMM: height, calibration: h, imageScale: imageScale, holeDiameterMM: d)
        }
    }

    /// Looks for holes in a grayscale copy of the photo, off the main thread, and adds
    /// them as suggestions. Returns how many were added, or nil if the search couldn't run.
    @discardableResult
    public func findHoles(in image: GrayImage, imageScale: Double, detector: any HoleDetecting = ContrastHoleDetector()) async -> Int? {
        guard !isDetecting, let search = holeSearch(imageScale: imageScale) else { return nil }
        isDetecting = true
        defer { isDetecting = false }
        let holes = await Task.detached(priority: .userInitiated) { detector.detect(search, in: image) }.value
        return propose(holes, algorithm: detector.algorithm, version: detector.version)
    }

    /// Stores a detector's proposals unchanged as a candidate analysis, then adds them as
    /// suggestions. Holes already marked or turned down are skipped, and suggestions from
    /// an earlier run that nobody touched are replaced. Undo takes the suggestions back
    /// off; the stored run stays. Returns how many were added.
    @discardableResult
    public func propose(_ holes: [DetectedHole], algorithm: String, version: String) -> Int? {
        guard let h = homography, let diameter = holeDiameterMM else { return nil }
        let t = template
        let drafts = holes.map {
            ObservationDraft(kind: .hit, image: $0.image, target: $0.target,
                             confidence: $0.confidence, review: .proposed, count: $0.count)
        }
        guard let (run, stored) = app.perform({ store -> (Analysis, [ShotObservation]) in
            let a = try store.addAnalysis(group: group.id, capture: capture.id, algorithm: algorithm, algorithmVersion: version,
                                          target: t?.bull, rule: t == nil ? nil : .edgeV1, holeDiameterMM: diameter,
                                          basedOn: basedOn, observations: drafts)
            return (a, try store.observations(analysis: a.id))
        }), stored.count == holes.count else { return nil }
        detection = DetectionRun(analysisID: run.id, algorithm: algorithm, version: version, proposed: holes.count)

        // Two holes can't be closer than this without touching, and a pair's combined
        // center is half a spacing from each.
        let tolerance = 0.75 * diameter
        let kept = marks.filter { !$0.isSuggested }.compactMap { h.apply($0.position) }
        let declined = rejections.compactMap { h.apply($0.position) }
        func near(_ points: [TargetPoint], _ p: TargetPoint) -> Bool { points.contains { $0.distance(to: p) < tolerance } }
        var added: [Mark] = []
        var declinedAgain: [Rejection] = []
        for (hole, o) in zip(holes, stored) {
            if near(kept, hole.target) { continue }
            if near(declined, hole.target) {
                declinedAgain.append(Rejection(origin: o.id, position: hole.image, count: hole.count))
                continue
            }
            added.append(Mark(position: hole.image, count: hole.count, isSuggested: true, confidence: hole.confidence,
                              origin: o.id, concern: hole.isAmbiguous ? hole.note ?? "Faint or irregular" : nil))
        }
        edit {
            marks.removeAll(where: \.isSuggested)
            marks += added
            rejections += declinedAgain
        }
        if let s = selection, !marks.contains(where: { $0.id == s }) { selection = nil }
        return added.count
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

    /// Observations as accepting would save them. Clear suggestions count as confirmed,
    /// since accepting is the person's review of what is on screen; ones that need a
    /// decision stay proposed and are not measured.
    public var drafts: [ObservationDraft] { observationDrafts(confirmingClear: true) }

    private func observationDrafts(confirmingClear: Bool) -> [ObservationDraft] {
        let h = homography
        let hits = marks.map { m in
            let proposed = confirmingClear ? m.needsDecision : m.isSuggested
            return ObservationDraft(kind: .hit, image: m.position, target: h?.apply(m.position),
                                    confidence: m.confidence, review: proposed ? .proposed : .confirmed, count: m.count,
                                    priorObservationID: m.origin)
        }
        let declined = rejections.map { r in
            ObservationDraft(kind: .hit, image: r.position, target: h?.apply(r.position),
                             review: .rejected, count: r.count, priorObservationID: r.origin)
        }
        let missDraft = misses > 0 ? [ObservationDraft(kind: .miss, review: .confirmed, count: misses)] : []
        return hits + declined + missDraft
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

    /// Why the result can't be accepted yet, or nil.
    public var acceptBlocker: String? {
        if shotCount == 0 { return "Mark at least one shot or miss." }
        let n = undecidedCount
        if n > 0 { return "\(n) suggested \(n == 1 ? "hole needs" : "holes need") a decision: confirm or remove \(n == 1 ? "it" : "each")." }
        return nil
    }

    /// Saves the marks as the group's accepted result. If another result was accepted
    /// meanwhile, both are kept and the error explains the choice.
    @discardableResult
    public func accept() -> Bool {
        guard acceptBlocker == nil else { return false }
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

    /// Keeps the photo for later. Marks placed so far are kept as an unaccepted candidate,
    /// with suggestions still marked as suggestions.
    public func saveForLater() {
        let drafts = observationDrafts(confirmingClear: false)
        app.perform { store in
            if !drafts.isEmpty {
                try store.addAnalysis(group: self.group.id, capture: self.capture.id, basedOn: self.basedOn, observations: drafts)
            }
            try store.setReview(self.capture.id, .deferred)
            try store.setGroupStatus(self.group.id, .deferred)
        }
    }
}
