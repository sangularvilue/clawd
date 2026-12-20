import Foundation
import Testing
@testable import CentroidAppModel

// MARK: - Fixture

final class Box<T> {
    var value: T
    init(_ value: T) { self.value = value }
}

/// A fresh journal in a temporary directory, with a clock the test moves by hand.
@MainActor
final class Fixture {
    let directory: URL
    let clock: Box<Date>
    let keys = EphemeralKeyProvider()
    let app: AppModel

    init(start: Date = Date(timeIntervalSince1970: 1_773_496_800)) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("centroid-app-" + UUID().uuidString)
        let clock = Box(start)
        self.clock = clock
        let store = try CentroidStore(directory: directory, keys: keys, clock: { clock.value })
        app = AppModel(store: store, clock: { clock.value })
    }

    func advance(minutes: Double) { clock.value = clock.value.addingTimeInterval(minutes * 60) }

    func temp(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("centroid-app-\(name)-" + UUID().uuidString)
    }

    /// A firearm with factory sights and original grips.
    func firearm(_ name: String = "Range pistol", chambering: String? = "9mm") -> Firearm {
        let collection = CollectionModel(app: app)
        return collection.addFirearm(Firearm(displayName: name, chambering: chambering, createdAt: clock.value),
                                     setup: [.factory(.frontSight), .factory(.rearSight), .factory(.grip, "Original grips")])!
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

func jpeg(_ name: String) -> Data {
    var data = Data("JPEG:\(name):".utf8)
    var x: UInt64 = 0x9E37_79B9_7F4A_7C15
    for c in name.unicodeScalars { x = x &* 31 &+ UInt64(c.value) }
    while data.count < 2048 {
        x ^= x << 13; x ^= x >> 7; x ^= x << 17
        data.append(UInt8(truncatingIfNeeded: x))
    }
    return data
}

/// A photo of the Letter template taken square-on at 10 pixels per millimeter.
enum SquarePhoto {
    static let template = PrintedTemplate.letterSingleBull
    static let pxPerMM = 10.0

    static var markPixels: [ImagePoint] {
        template.registrationMarks.map { ImagePoint(x: $0.x * pxPerMM, y: $0.y * pxPerMM) }
    }

    /// Where a point on the target (mm from bull center, y up) appears in the photo.
    static func pixel(_ x: Double, _ y: Double) -> ImagePoint {
        let c = template.bullCenters[0]
        return ImagePoint(x: (c.x + x) * pxPerMM, y: (c.y - y) * pxPerMM)
    }

    static let size = PixelSize(width: 215.9 * pxPerMM, height: 279.4 * pxPerMM)
}

// MARK: - First use and capture

@MainActor
@Suite struct CaptureFlowTests {
    @Test func firstUseShowsEmptyState() throws {
        let f = try Fixture()
        #expect(!f.app.hasAnyRecords)
        #expect(TodayModel(app: f.app).isEmpty)
        #expect(f.app.openSession == nil)
        _ = f.firearm()
        #expect(f.app.hasAnyRecords)
    }

    @Test func captureIsSavedBeforeReviewAndPinsTheActiveSetup() throws {
        let f = try Fixture()
        let pistol = f.firearm()
        let flow = SessionFlow(app: f.app)
        flow.defaults = CaptureDefaults(firearmID: pistol.id, distance: ShootingDistance(10, .yards)!, ammunition: "115 gr FMJ", expectedShots: 5)
        #expect(flow.chips.first { $0.kind == .location }?.value == "None")
        #expect(flow.chips.first { $0.kind == .setup }?.isSet == true)

        let saved = try #require(flow.capture(jpeg("one"), source: .camera, capturedAt: f.clock.value))
        #expect(saved.confirmation == "Saved · safe to close")
        #expect(saved.group.setup.revisionID == flow.activeSetup?.id)
        #expect(saved.group.firearmLabel == "Range pistol")
        #expect(f.app.reviewQueue.map(\.id) == [saved.capture.id])
        #expect(f.app.openSession?.id == flow.session?.id)
        #expect(try f.app.store.originalData(of: saved.capture.id) == jpeg("one"))

        let again = try #require(flow.capture(jpeg("one"), source: .photos, capturedAt: nil))
        #expect(again.confirmation.contains("matches an earlier one"))
        #expect(flow.groups.count == 2)
    }

    @Test func reopeningResumesTheOpenSessionWithItsDefaults() throws {
        let f = try Fixture()
        let pistol = f.firearm()
        let flow = SessionFlow(app: f.app)
        flow.defaults = CaptureDefaults(firearmID: pistol.id, distance: ShootingDistance(15, .meters)!, expectedShots: 10)
        flow.start(venue: "  ")
        #expect(flow.session?.venue == nil)
        flow.capture(jpeg("a"), source: .camera, capturedAt: nil)

        let resumed = SessionFlow(app: f.app)
        #expect(resumed.session?.id == flow.session?.id)
        #expect(resumed.defaults.distance == ShootingDistance(15, .meters)!)
        #expect(resumed.defaults.expectedShots == 10)
        #expect(resumed.groups.count == 1)
    }

    @Test func locationChosenBeforeStartingIsUsedOnce() throws {
        let f = try Fixture()
        let flow = SessionFlow(app: f.app)
        flow.pendingVenue = "North range"
        #expect(flow.chips.first { $0.kind == .location }?.value == "North range")
        flow.capture(jpeg("v"), source: .camera, capturedAt: nil)
        #expect(flow.session?.venue == "North range")
        #expect(flow.pendingVenue == nil)
        flow.close()
        flow.start()
        #expect(flow.session?.venue == nil)
    }

    @Test func setupChangeFromNextGroupLeavesEarlierGroupsAlone() throws {
        let f = try Fixture()
        let pistol = f.firearm()
        let flow = SessionFlow(app: f.app)
        flow.defaults.firearmID = pistol.id
        let first = try #require(flow.capture(jpeg("first"), source: .camera, capturedAt: nil)).group
        let before = try #require(flow.activeSetup)

        f.advance(minutes: 20)
        var draft = try #require(flow.setupDraft())
        #expect(!draft.hasChanges)
        let grip = try #require(draft.items.firstIndex { $0.slot == .grip })
        draft.items[grip].state = .aftermarket
        draft.items[grip].label = "Walnut grips"
        draft.name = "Walnut"
        #expect(draft.hasChanges)
        #expect(draft.differenceSummary.contains("Grip changed"))

        let plan = try flow.preview(draft, scope: .fromNextGroup).get()
        #expect(plan.repins.isEmpty)
        #expect(flow.apply(plan))
        f.advance(minutes: 1)
        let second = try #require(flow.capture(jpeg("second"), source: .camera, capturedAt: nil)).group

        #expect(try f.app.store.group(first.id)?.setup.revisionID == before.id)
        #expect(second.setup.revisionID == flow.activeSetup?.id)
        #expect(second.setup.revisionID != before.id)
    }

    @Test func closingCountsRoundsAndLeavesUnreviewedPhotosQueued() throws {
        let f = try Fixture()
        let pistol = f.firearm()
        let flow = SessionFlow(app: f.app)
        flow.defaults = CaptureDefaults(firearmID: pistol.id, distance: ShootingDistance(10, .yards)!, expectedShots: 5)
        flow.capture(jpeg("g1"), source: .camera, capturedAt: nil)
        f.advance(minutes: 5)
        flow.capture(jpeg("g2"), source: .camera, capturedAt: nil)

        var summary = try #require(flow.closeSummary())
        #expect(summary.firearms.count == 1)
        #expect(summary.firearms[0].groupsWithoutRounds.count == 2)
        #expect(summary.unresolvedCaptures.count == 2)

        flow.fillRoundsFromShotCounts(for: pistol.id)
        summary = try #require(flow.closeSummary())
        #expect(summary.firearms[0].groupsWithoutRounds.isEmpty)
        #expect(summary.firearms[0].recorded.total == 10)

        #expect(flow.reconcile(firearm: pistol.id, statedTotal: 50) == .residual(40, hasUnknownEntries: false))
        flow.confirmResidual(firearm: pistol.id, rounds: 40)
        #expect(flow.reconcile(firearm: pistol.id, statedTotal: 50) == .balanced)
        #expect(flow.reconcile(firearm: pistol.id, statedTotal: 30) == .totalBelowEntries(by: 20))

        flow.close()
        #expect(f.app.openSession == nil)
        #expect(f.app.reviewQueue.count == 2)
    }

    @Test func importedPhotosGetOneSessionPerDayWhenReviewed() throws {
        let f = try Fixture()
        let morning = f.clock.value.addingTimeInterval(-3 * 86_400)
        let items = ["a", "b", "c"].enumerated().map { i, name in
            BatchImportItem(sourceKey: name, captureTimes: [morning.addingTimeInterval(Double(i) * 600)], load: { jpeg(name) })
        }
        let report = try #require(f.app.perform { try $0.importBatch(jobID: UUID(), items: items) })
        #expect(report.imported.count == 3)
        let today = TodayModel(app: f.app)
        today.refresh()
        #expect(today.review.map(\.title) == ["Imported photo", "Imported photo", "Imported photo"])
        #expect(today.review.allSatisfy { $0.group == nil })

        let groups = f.app.reviewQueue.reversed().compactMap { f.app.groupForReview($0) }
        #expect(groups.count == 3)
        #expect(Set(groups.map(\.sessionID)).count == 1)
        #expect(f.app.groupForReview(f.app.reviewQueue[0])?.id == groups.last?.id)
        let session = try #require(try f.app.store.session(groups[0].sessionID))
        #expect(session.startedAt == morning)
        #expect(session.endedAt == morning.addingTimeInterval(1200))
        #expect(f.app.openSession == nil)
        #expect(try f.app.store.captures(session: session.id).count == 3)
        today.refresh()
        #expect(today.review.allSatisfy { $0.title == "Unassigned" })
    }

    @Test func savingForLaterKeepsThePhotoQueued() throws {
        let f = try Fixture()
        let flow = SessionFlow(app: f.app)
        let saved = try #require(flow.capture(jpeg("later"), source: .camera, capturedAt: nil))
        #expect(saved.group.firearmID == nil)
        flow.saveForLater(saved.capture)
        #expect(f.app.reviewQueue.first?.review == .deferred)
        #expect(try f.app.store.group(saved.group.id)?.status == .deferred)
    }
}

// MARK: - Marking

@MainActor
@Suite struct MarkingTests {
    func marking(_ f: Fixture, expectedShots: Int? = 5) throws -> (MarkingModel, ShotGroup) {
        let pistol = f.firearm()
        let flow = SessionFlow(app: f.app)
        flow.defaults = CaptureDefaults(firearmID: pistol.id, distance: ShootingDistance(10, .yards)!, expectedShots: expectedShots)
        let saved = try #require(flow.capture(jpeg("target"), source: .camera, capturedAt: nil))
        return (MarkingModel(app: f.app, group: saved.group, capture: saved.capture, imageSize: SquarePhoto.size), saved.group)
    }

    @Test func editingIsUndoableAndCountsOverlapsAndMisses() throws {
        let f = try Fixture()
        let (m, _) = try marking(f, expectedShots: 5)
        #expect(m.holeDiameterMM == 9.0)
        let a = m.add(at: ImagePoint(x: 100, y: 100))
        let b = m.add(at: ImagePoint(x: 120, y: 100))
        #expect(m.number(of: b.id) == 2)
        m.setCount(b.id, 2)
        m.setMisses(1)
        #expect(m.shotCount == 4)
        #expect(m.discrepancy == -1)

        m.nudge(a.id, dx: 1, dy: -1)
        #expect(m.marks[0].position == ImagePoint(x: 101, y: 99))
        m.undo()
        #expect(m.marks[0].position == ImagePoint(x: 100, y: 100))
        m.redo()
        #expect(m.marks[0].position == ImagePoint(x: 101, y: 99))

        m.add(at: ImagePoint(x: -50, y: 99_999))
        #expect(m.marks.last?.position == ImagePoint(x: 0, y: SquarePhoto.size.height))
        #expect(m.discrepancy == nil)

        #expect(m.mark(near: ImagePoint(x: 118, y: 102), radius: 10)?.id == b.id)
        #expect(m.mark(near: ImagePoint(x: 400, y: 400), radius: 10) == nil)

        m.remove(b.id)
        #expect(m.marks.count == 2)
        m.undo()
        #expect(m.marks.count == 3)
        #expect(m.canRedo)
        m.add(at: ImagePoint(x: 10, y: 10))
        #expect(!m.canRedo)
    }

    @Test func uncalibratedMarksCountShotsButMeasureNothing() throws {
        let f = try Fixture()
        let (m, _) = try marking(f)
        for i in 0..<5 { m.add(at: ImagePoint(x: 100 + Double(i) * 5, y: 100)) }
        #expect(m.evaluation.needsCalibration)
        #expect(m.evaluation.metrics == nil)
        #expect(m.score == nil)
    }

    @Test func templateCalibrationMeasuresAndScores() throws {
        let f = try Fixture()
        let (m, group) = try marking(f)
        m.beginCalibration(.template(SquarePhoto.template, bull: 0))
        #expect(m.calibration?.prompt == "Tap the top-left mark")
        for p in SquarePhoto.markPixels { m.calibration?.place(p) }
        #expect(m.isCalibrated)

        for (x, y) in [(-2.0, 0.0), (2, 0), (0, 2), (0, -2), (0, 0)] { m.add(at: SquarePhoto.pixel(x, y)) }
        let target = try #require(m.target(of: m.marks[0]))
        #expect(abs(target.x + 2) < 1e-6 && abs(target.y) < 1e-6)

        let metrics = try #require(m.evaluation.metrics)
        #expect(abs(metrics.meanRadius! - 1.6) < 1e-6)
        #expect(abs(metrics.extremeSpread! - 4) < 1e-6)
        let score = try #require(m.score)
        #expect(score.total == 50)
        #expect(score.isComplete)

        #expect(m.accept())
        let card = try f.app.store.scorecard(group.id)
        #expect(card.analysis?.state == .accepted)
        #expect(card.score?.total == 50)
        #expect(card.analysis?.holeDiameterMM == 9.0)
        #expect(f.app.reviewQueue.isEmpty)

        // Reopening restores the calibration and the accepted marks for correction.
        let capture = try #require(try f.app.store.captures(group: group.id).first)
        let reopened = MarkingModel(app: f.app, group: card.group, capture: capture, imageSize: SquarePhoto.size)
        #expect(reopened.template == SquarePhoto.template)
        #expect(reopened.marks.count == 5)
        #expect(reopened.basedOn == card.analysis?.id)

        f.advance(minutes: 1)
        reopened.move(reopened.marks[4].id, to: SquarePhoto.pixel(0, 1))
        #expect(reopened.accept())
        let corrected = try f.app.store.scorecard(group.id)
        #expect(corrected.analysis?.id != card.analysis?.id)
        #expect(corrected.analysis?.basedOn == card.analysis?.id)
        #expect(try f.app.store.analyses(group: group.id).count == 2)
    }

    @Test func paperCornerCalibrationIsRestoredOnReopen() throws {
        let f = try Fixture()
        let (m, group) = try marking(f)
        m.beginCalibration(.a4)
        for p in [ImagePoint(x: 0, y: 0), ImagePoint(x: 2100, y: 0), ImagePoint(x: 2100, y: 2970), ImagePoint(x: 0, y: 2970)] {
            m.calibration?.place(p)
        }
        #expect(m.saveCalibration())
        let capture = try #require(try f.app.store.captures(group: group.id).first)
        let reopened = MarkingModel(app: f.app, group: group, capture: capture, imageSize: nil)
        #expect(reopened.calibration?.mode == .a4)
        #expect(reopened.template == nil)
        let center = try #require(reopened.homography?.apply(ImagePoint(x: 1050, y: 1485)))
        #expect(abs(center.x) < 1e-6 && abs(center.y) < 1e-6)
    }

    @Test func draftSavedForLaterIsResumed() throws {
        let f = try Fixture()
        let (m, group) = try marking(f)
        m.add(at: ImagePoint(x: 10, y: 10))
        m.add(at: ImagePoint(x: 20, y: 20))
        m.setMisses(1)
        m.saveForLater()
        #expect(try f.app.store.acceptedAnalysis(group: group.id) == nil)
        #expect(f.app.reviewQueue.first?.review == .deferred)

        let capture = try #require(try f.app.store.captures(group: group.id).first)
        let resumed = MarkingModel(app: f.app, group: group, capture: capture, imageSize: nil)
        #expect(resumed.marks.map(\.position) == [ImagePoint(x: 10, y: 10), ImagePoint(x: 20, y: 20)])
        #expect(resumed.misses == 1)
        #expect(resumed.basedOn == nil)
    }
}

// MARK: - Group detail, journal and analytics

@MainActor
@Suite struct ReviewTests {
    /// Records a calibrated group with the given impacts (mm from bull center).
    @discardableResult
    func group(_ f: Fixture, firearm: Firearm?, distance: ShootingDistance?, shots: [(Double, Double)], venue: String? = nil) throws -> ShotGroup {
        let flow = SessionFlow(app: f.app)
        flow.defaults = CaptureDefaults(firearmID: firearm?.id, distance: distance, ammunition: "Club ammo", expectedShots: shots.count)
        if flow.session == nil { flow.start(venue: venue) }
        let saved = try #require(flow.capture(jpeg(UUID().uuidString), source: .camera, capturedAt: nil))
        let m = MarkingModel(app: f.app, group: saved.group, capture: saved.capture, imageSize: SquarePhoto.size)
        m.beginCalibration(.template(SquarePhoto.template, bull: 0))
        for p in SquarePhoto.markPixels { m.calibration?.place(p) }
        for (x, y) in shots { m.add(at: SquarePhoto.pixel(x, y)) }
        #expect(m.accept())
        flow.close()
        f.advance(minutes: 60)
        return try #require(try f.app.store.group(saved.group.id))
    }

    @Test func setupCorrectionIsLoggedAndUndoable() throws {
        let f = try Fixture()
        let pistol = f.firearm()
        let g = try group(f, firearm: pistol, distance: ShootingDistance(10, .yards)!, shots: [(0, 0), (3, 0)])
        let detail = GroupDetailModel(app: f.app, groupID: g.id)
        detail.refresh()
        let original = try #require(detail.group?.setup)
        #expect(detail.metricRows.contains { $0.label == "Mean radius" && $0.value == "1.5 mm" })
        #expect(detail.numberedMarks.map(\.number) == [1, 2])
        #expect(detail.numberedMarks[1].label == "Mark 2, 3.0 millimeters right, level")

        detail.correctSetup(to: .unknown)
        #expect(detail.group?.setup == .unknown)
        #expect(detail.lastCorrection != nil)
        #expect(!detail.history.isEmpty)

        detail.undoLastCorrection()
        #expect(detail.group?.setup == original)
        #expect(detail.lastCorrection == nil)
    }

    @Test func assigningAFirearmLaterPinsItsSetupAtGroupTime() throws {
        let f = try Fixture()
        let g = try group(f, firearm: nil, distance: ShootingDistance(10, .yards)!, shots: [(0, 0)])
        let pistol = f.firearm()
        let detail = GroupDetailModel(app: f.app, groupID: g.id)
        detail.assign(pistol.id)
        // The firearm's first setup starts after the group, so the setup stays unknown.
        #expect(detail.group?.firearmID == pistol.id)
        #expect(detail.group?.setup == .unknown)
        detail.setRounds(1)
        #expect(detail.rounds?.rounds == 1)
    }

    @Test func journalSearchAndSummaries() throws {
        let f = try Fixture()
        let pistol = f.firearm("Club pistol")
        try group(f, firearm: pistol, distance: ShootingDistance(25, .meters)!, shots: [(0, 0), (4, 0), (0, 4)], venue: "North range")
        try group(f, firearm: nil, distance: nil, shots: [(1, 1)])

        let journal = JournalModel(app: f.app)
        journal.refresh()
        #expect(journal.entries.count == 2)
        let older = try #require(journal.entries.last)
        #expect(older.groups[0].firearmLabel == "Club pistol")
        #expect(older.groups[0].summary.hasPrefix("3 shots · "))
        #expect(older.groups[0].score != nil)
        #expect(older.distanceBadges == ["25 m"])
        let newer = try #require(journal.entries.first)
        #expect(newer.groups[0].firearmLabel == "Unassigned")
        #expect(newer.groups[0].summary == "1 shot · too few located for spread")
        #expect(newer.groups[0].setup.text == "Setup unknown")

        journal.query = "north"
        #expect(journal.filtered.map(\.id) == [older.id])
        journal.query = "club pistol"
        #expect(journal.filtered.map(\.id) == [older.id])
        journal.query = ""
        #expect(journal.sections.flatMap(\.entries).count == 2)
    }

    @Test func analyticsUsesOneDistanceAndCountsExclusions() throws {
        let f = try Fixture()
        let pistol = f.firearm()
        let ten = ShootingDistance(10, .yards)!
        try group(f, firearm: pistol, distance: ten, shots: [(0, 0), (2, 0)])
        try group(f, firearm: pistol, distance: ten, shots: [(0, 0), (4, 0)])
        try group(f, firearm: pistol, distance: ten, shots: [(0, 0), (6, 0)])
        try group(f, firearm: pistol, distance: ten, shots: [(0, 0)])
        try group(f, firearm: pistol, distance: ShootingDistance(25, .yards)!, shots: [(0, 0), (9, 0)])
        try group(f, firearm: pistol, distance: nil, shots: [(0, 0), (1, 0)])

        let a = AnalyticsModel(app: f.app)
        a.refresh()
        #expect(a.selectedDistance == ten)
        #expect(a.distanceOptions.map(\.label) == ["10 yd", "25 yd"])
        #expect(a.points.count == 4)
        #expect(a.tooFewToMeasure == 1)
        #expect(abs(a.medianMeanRadius! - 2) < 1e-9)
        #expect(a.sampleSummary == "4 groups · 7 shots · 2 excluded")
        #expect(a.exclusionNotes.contains("1 group with no recorded distance"))
        #expect(a.exclusionNotes.contains("1 group with fewer than two located shots (no spread)"))
        #expect(a.combinations.count == 1)
        #expect(a.impacts.count == 6)
        #expect(a.distributionExtent >= 10)

        a.filters.distanceKey = ShootingDistance(25, .yards)!.comparisonKey
        a.refresh()
        #expect(a.points.count == 1)
        #expect(abs(a.medianExtremeSpread! - 9) < 1e-9)
    }
}

// MARK: - Collection and care

@MainActor
@Suite struct CollectionTests {
    @Test func careVisitWithCostIsOneExpenseAndAccessoryCleaningDoesNotReset() throws {
        let f = try Fixture()
        let pistol = f.firearm()
        let detail = FirearmDetailModel(app: f.app, firearm: pistol)
        detail.refresh()
        #expect(detail.sinceCleaningText == "No cleaning recorded")

        detail.logCare([.cleaned, .inspected], scope: .firearm, performed: .exact(f.clock.value), cost: Money(minorUnits: 4500, currency: "USD"))
        #expect(detail.care.count == 2)
        #expect(Set(detail.care.compactMap(\.visitID)).count == 1)
        let expenses = try f.app.store.expenses()
        #expect(expenses.count == 1)
        #expect(expenses[0].links.count == 3)

        f.advance(minutes: 30)
        detail.setPriorEstimate(2000, asOf: Date(timeIntervalSince1970: 1_600_000_000))
        #expect(detail.priorEstimate?.total == 2000)
        #expect(detail.recorded.total == 0)

        let flow = SessionFlow(app: f.app)
        flow.defaults.firearmID = pistol.id
        flow.start()
        flow.addUnscored(firearm: pistol.id, rounds: 50)
        f.advance(minutes: 30)
        let cleaningBefore = try #require(f.app.store.sinceCleaning(firearm: pistol.id).lastCleaning)

        let optic = try #require(CollectionModel(app: f.app).addAccessory(Accessory(category: "Optic", label: "Red dot", createdAt: f.clock.value)))
        detail.logCare([.cleaned], scope: .accessoriesOnly, accessories: [optic.id], performed: .exact(f.clock.value))
        detail.refresh()
        #expect(detail.since?.lastCleaning?.id == cleaningBefore.id)
        #expect(detail.sinceCleaningText == "50 recorded since cleaning")
        #expect(detail.timeline.contains { $0.kind == .usage && $0.title == "Prior use (estimate)" })
        #expect(detail.timeline.contains { $0.kind == .setup })
    }

    @Test func privateDetailsAreHiddenUntilRevealed() throws {
        let f = try Fixture()
        let pistol = f.firearm()
        let detail = FirearmDetailModel(app: f.app, firearm: pistol)
        detail.refresh()
        #expect(!detail.hasPrivateDetails)
        detail.savePrivate(PrivateDetails(serial: "AB-00123"))
        #expect(detail.hasPrivateDetails)
        detail.hidePrivate()
        #expect(detail.revealedPrivate == nil)
        detail.revealPrivate()
        #expect(detail.revealedPrivate?.serial == "AB-00123")
        #expect(detail.revealedPrivate?.maskedSerial == "••••••23")
        detail.savePrivate(PrivateDetails())
        #expect(!detail.hasPrivateDetails)
    }

    @Test func remindersAndArchive() throws {
        let f = try Fixture()
        let pistol = f.firearm()
        let detail = FirearmDetailModel(app: f.app, firearm: pistol)
        detail.addReminder(.date(f.clock.value.addingTimeInterval(3 * 86_400)))
        let today = TodayModel(app: f.app)
        today.refresh()
        #expect(today.upcoming.count == 1)

        detail.snooze(detail.reminders[0], days: 7)
        today.refresh()
        #expect(today.upcoming.isEmpty)

        detail.complete(detail.reminders[0])
        #expect(detail.care.count == 1)
        if case .completed = detail.reminders[0].state {} else { Issue.record("reminder not completed") }

        detail.archive(status: .sold)
        #expect(f.app.firearms.isEmpty)
        #expect(f.app.archivedFirearms.map(\.id) == [pistol.id])
        let collection = CollectionModel(app: f.app)
        collection.refresh()
        #expect(collection.cards.isEmpty)
        collection.showArchived = true
        collection.refresh()
        #expect(collection.cards.count == 1)
        detail.restoreFromArchive()
        #expect(f.app.firearms.map(\.id) == [pistol.id])
    }

    @Test func collectionShowsWhereAccessoriesAreFitted() throws {
        let f = try Fixture()
        let pistol = f.firearm()
        let collection = CollectionModel(app: f.app)
        let dot = try #require(collection.addAccessory(Accessory(category: "Optic", label: "Red dot", createdAt: f.clock.value)))
        f.advance(minutes: 1)
        let flow = SessionFlow(app: f.app)
        flow.defaults.firearmID = pistol.id
        var draft = try #require(flow.setupDraft())
        draft.fit(dot, in: .optic)
        #expect(flow.apply(try flow.preview(draft, scope: .fromNextGroup).get()))
        collection.refresh()
        #expect(collection.accessories.first?.fittedTo == "Range pistol")
        #expect(collection.cards.first?.setupName == "Factory")
        #expect(collection.cards.first?.recorded == "0 recorded")
    }
}

// MARK: - Privacy, transfer, formatting, templates

struct FakeAuthenticator: Authenticator {
    let succeeds: Bool
    func authenticate(reason: String) async -> Bool { succeeds }
}

@MainActor
@Suite struct PlatformTests {
    @Test func privacyLockObscuresAndRelocksAfterTimeout() async {
        let lock = PrivacyLock(isEnabled: true, timeout: 60)
        #expect(lock.isLocked)
        #expect(await lock.unlock(with: FakeAuthenticator(succeeds: false)) == false)
        #expect(await lock.unlock(with: FakeAuthenticator(succeeds: true)))

        let t0 = Date(timeIntervalSince1970: 0)
        lock.scene(.inactive, at: t0)
        #expect(lock.isObscured)
        lock.scene(.active, at: t0)
        #expect(!lock.isObscured && !lock.isLocked)

        lock.scene(.background, at: t0)
        lock.scene(.active, at: t0.addingTimeInterval(30))
        #expect(!lock.isLocked)
        lock.scene(.background, at: t0.addingTimeInterval(40))
        lock.scene(.active, at: t0.addingTimeInterval(101))
        #expect(lock.isLocked)

        lock.setEnabled(false)
        #expect(!lock.isLocked)
        lock.scene(.background, at: t0)
        lock.scene(.active, at: t0.addingTimeInterval(1000))
        #expect(!lock.isLocked)
    }

    @Test func exportAndBackupRoundTrip() throws {
        let f = try Fixture()
        let pistol = f.firearm()
        let flow = SessionFlow(app: f.app)
        flow.defaults.firearmID = pistol.id
        flow.capture(jpeg("x"), source: .camera, capturedAt: nil)

        let transfer = DataTransfer(app: f.app)
        let csv = try #require(transfer.exportCSV(into: f.temp("csv")))
        #expect(csv.map(\.lastPathComponent).sorted() == ["centroid-care.csv", "centroid-groups.csv", "centroid-observations.csv", "centroid-usage.csv"])
        #expect(try String(contentsOf: csv[0], encoding: .utf8).contains("Range pistol"))

        let folder = try #require(transfer.backup(into: f.temp("backup"), includePrivate: false, passphrase: nil))
        let other = try Fixture()
        let otherTransfer = DataTransfer(app: other.app)
        let preview = try #require(otherTransfer.preview(folder, passphrase: nil))
        let lines = DataTransfer.describe(preview)
        #expect(lines.contains("1 new firearms"))
        #expect(lines.contains("1 new photos"))
        #expect(otherTransfer.restore(folder, passphrase: nil) != nil)
        #expect(other.app.firearms.map(\.id) == [pistol.id])
        let again = try #require(otherTransfer.preview(folder, passphrase: nil))
        #expect(DataTransfer.describe(again) == ["Nothing new: everything in this backup is already here"])
    }

    @Test func errorsReadAsSentences() throws {
        #expect(AppModel.describe(StoreError.wrongPassphrase) == "That passphrase doesn't open this backup.")
        #expect(AppModel.describe(StoreError.planning(.emptySelection)) == "Select at least one group.")
        let f = try Fixture()
        f.app.perform { _ in throw StoreError.stalePlan(GroupID()) }
        #expect(f.app.errorMessage == "Something changed while you were editing. Review the change again.")
        #expect(f.app.changeCount == 0)
    }

    @Test func formatting() {
        #expect(Format.offset(TargetPoint(x: 4.2, y: 1.0)) == "4.2 mm right, 1.0 mm high")
        #expect(Format.offset(TargetPoint(x: -0.01, y: -3)) == "centered, 3.0 mm low")
        #expect(Format.millimeters(nil) == "—")
        #expect(Format.distance(nil) == "Distance unknown")
        #expect(Format.shots(1) == "1 shot")
        #expect(Format.groups(3) == "3 groups")
        #expect(Format.markLabel(number: 3, target: nil, count: 2) == "Mark 3, 2 overlapping shots, position not measured")
        #expect(HoleSize.guess(chambering: "9mm Luger") == 9.0)
        #expect(HoleSize.guess(chambering: ".22 LR") == 5.6)
        #expect(HoleSize.guess(chambering: ".45 ACP") == 11.5)
        #expect(HoleSize.guess(chambering: "Unknown wildcat") == nil)
        #expect(HoleSize.guess(chambering: nil) == nil)
        // Status is never color alone.
        for s in [GroupStatus.open, .awaitingReview, .deferred, .reviewed] {
            #expect(!Format.status(s).symbol.isEmpty && !Format.status(s).text.isEmpty)
        }
    }

    @Test(arguments: PrintedTemplate.catalog)
    func templatePDFIsAValidOnePageDocumentAtActualSize(_ t: PrintedTemplate) throws {
        let pdf = TemplatePDF.render(t)
        let text = String(decoding: pdf, as: UTF8.self)
        #expect(text.hasPrefix("%PDF-1.4"))
        #expect(text.hasSuffix("%%EOF\n"))
        let (w, h) = t.paper.size
        #expect(text.contains(String(format: "/MediaBox [0 0 %.2f %.2f]", w * 72 / 25.4, h * 72 / 25.4)))
        #expect(text.contains("Centroid \(t.code) v\(t.version)"))

        // Every cross-reference offset points at its object.
        let bytes = [UInt8](pdf)
        let startxref = try #require(text.range(of: "startxref\n", options: .backwards))
        let xrefOffset = try #require(Int(text[startxref.upperBound...].prefix { $0.isNumber }))
        #expect(String(decoding: bytes[xrefOffset..<xrefOffset + 4], as: UTF8.self) == "xref")
        let table = String(decoding: bytes[xrefOffset...], as: UTF8.self).split(separator: "\n")
        let count = try #require(Int(table[1].split(separator: " ")[1]))
        for i in 1..<count {
            let offset = try #require(Int(table[2 + i].prefix(10)))
            #expect(String(decoding: bytes[offset..<offset + 8], as: UTF8.self).hasPrefix("\(i) 0 obj"))
        }

        // The content stream length matches.
        let lengthRange = try #require(text.range(of: "/Length "))
        let length = try #require(Int(text[lengthRange.upperBound...].prefix { $0.isNumber }))
        let streamStart = try #require(text.range(of: "stream\n"))
        let start = text.utf8.distance(from: text.startIndex, to: streamStart.upperBound)
        #expect(String(decoding: bytes[(start + length)..<(start + length + 10)], as: UTF8.self) == "\nendstream")
    }
}
