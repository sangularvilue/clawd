import CentroidCore
import CentroidMeasure
import Foundation
import Testing
@testable import CentroidStore

/// Release A ships when these two scenarios pass after restart and restore.
@Suite("Release A acceptance")
struct AcceptanceTests {
    // MARK: Spec §04 example: one session, one sheet, two setups

    struct TwoSetupIDs {
        var firearm: FirearmID
        var revisionA: SetupRevisionID
        var revisionB: SetupRevisionID
        var revisionC: SetupRevisionID
        var group1: GroupID
        var group2: GroupID
    }

    func runTwoSetupExample(_ h: Harness) throws -> TwoSetupIDs {
        let store = h.store!
        h.now = at(9, 55)
        let mark = try store.addFirearm(Firearm(displayName: "Mark I", createdAt: h.now))

        // 10:00 · Select Mark I, factory sights and original grips → Revision A active.
        h.now = at(10)
        let a = try store.changeSetup(SetupChangeRequest(
            firearm: mark, items: [.factoryFront, .factoryRear, .originalGrips], name: "Factory", effectiveAt: h.now
        )).revisions[0]
        let session = try store.startSession(Session(startedAt: h.now, timeZoneID: chicago.identifier, createdAt: h.now))
        let (sheet, bulls) = try store.addSheet(Sheet(sessionID: session.id, templateCode: "C10-LTR", templateVersion: 1, createdAt: h.now), bulls: 2)

        // 10:15 · Photograph upper bull and defer review → Group 1 pins A.
        h.now = at(10, 15)
        let g1 = try store.recordGroup(session: session.id, firearm: mark.id, distance: ShootingDistance(25, .yards),
                                       ammunition: "Standard velocity", expectedShots: 5, bull: bulls[0].id, startedAt: h.now)
        let photo1 = try store.ingestPhoto(photo("sheet-upper"), source: .camera, capturedAt: h.now, session: session.id, sheet: sheet.id, groups: [g1.id])
        try store.setReview(photo1.id, .deferred)

        // 10:30 · Record different grips, keep the sights → Revision B active.
        h.now = at(10, 30)
        let planB = try store.changeSetup(SetupChangeRequest(
            firearm: mark, items: [.factoryFront, .factoryRear, .walnutGrips], name: "Walnut", effectiveAt: h.now
        ))
        #expect(planB.difference.summary == "Grip changed · sights unchanged")
        let b = planB.revisions[0]

        // 10:45 · Photograph lower bull on the same paper → Group 2 pins B.
        h.now = at(10, 45)
        let g2 = try store.recordGroup(session: session.id, firearm: mark.id, distance: ShootingDistance(25, .yards),
                                       ammunition: "Standard velocity", expectedShots: 5, bull: bulls[1].id, startedAt: h.now)
        try store.ingestPhoto(photo("sheet-both"), source: .camera, capturedAt: h.now, session: session.id, sheet: sheet.id, groups: [g2.id])
        try store.endSession(session.id, at: at(11))

        // 18:00 · Score both photographs at home.
        h.now = at(18)
        for g in [g1, g2] {
            let capture = try #require(try store.captures(group: g.id).first)
            let analysis = try store.addAnalysis(
                group: g.id, capture: capture.id, target: PrintedTemplate.tenRing, rule: .edgeV1, holeDiameterMM: 5.6,
                observations: shots([(-3, 0), (3, 0), (0, 4), (1, -2), (-1, 1)])
            )
            try store.accept(analysis.id, replacing: nil)
            try store.setReview(capture.id, .reviewed)
        }

        // Next month · Return to original grips → Revision C shares A's combination key.
        h.now = at(10, month: 4)
        let c = try store.changeSetup(SetupChangeRequest(
            firearm: mark, items: [.factoryFront, .factoryRear, .originalGrips], name: "Factory again", effectiveAt: h.now
        )).revisions[0]

        return TwoSetupIDs(firearm: mark.id, revisionA: a.id, revisionB: b.id, revisionC: c.id, group1: g1.id, group2: g2.id)
    }

    func verifyTwoSetupExample(_ store: CentroidStore, _ ids: TwoSetupIDs) throws {
        let card1 = try store.scorecard(ids.group1)
        let card2 = try store.scorecard(ids.group2)
        #expect(card1.group.setup == .revision(ids.revisionA))
        #expect(card2.group.setup == .revision(ids.revisionB))
        #expect(card1.components.contains("grip: Original grips"))
        #expect(card2.components.contains("grip: Walnut grips"))
        #expect(card1.components.contains("sights: Factory front sight"))
        #expect(card1.firearmLabel == "Mark I")
        #expect(card1.group.distance?.label == "25 yd")

        // Both groups: (−3,0),(3,0),(0,4),(1,−2),(−1,1) → center (0, 0.6).
        let m = try #require(card1.evaluation.metrics)
        #expect(abs(m.center!.x) < 1e-9 && abs(m.center!.y - 0.6) < 1e-9)
        #expect(card1.evaluation.countDiscrepancy == nil)
        #expect(card1.score?.total == 50)
        #expect(card1.score?.isComplete == true)

        let a = try #require(try store.revision(ids.revisionA))
        let c = try #require(try store.revision(ids.revisionC))
        #expect(a.combinationKey == c.combinationKey)
        #expect(ids.revisionA != ids.revisionC)
        let b = try #require(try store.revision(ids.revisionB))
        #expect(b.combinationKey != a.combinationKey)
        #expect(try store.activeRevision(for: ids.firearm, at: at(12, month: 4))?.id == ids.revisionC)
        #expect(try store.reviewQueue().isEmpty)
        #expect(try store.db.foreignKeyViolations().isEmpty)
    }

    @Test("Two setups on one sheet: groups keep the setup pinned at capture, after restart and restore")
    func twoSetupExample() throws {
        let h = try Harness()
        let ids = try runTwoSetupExample(h)
        try verifyTwoSetupExample(h.store, ids)

        try h.restart()
        try verifyTwoSetupExample(h.store, ids)

        let backup = h.tempDirectory("backup")
        try h.store.writeBackup(to: backup)
        let device = try Harness.freshDevice(start: h.now)
        let preview = try device.store.previewRestore(from: backup)
        #expect(preview.conflicts.isEmpty)
        #expect(preview.tables["shot_group"]?.new == 2)
        #expect(preview.mediaFilesToCopy == 2)
        try device.store.restore(from: backup)
        try verifyTwoSetupExample(device.store, ids)
        #expect(try device.store.originalData(of: try device.store.captures(group: ids.group1)[0].id) == photo("sheet-upper"))

        // Restoring again changes nothing.
        let again = try device.store.restore(from: backup)
        #expect(again.newRecords == 0)
        #expect(again.conflicts.isEmpty)
        try device.restart()
        try verifyTwoSetupExample(device.store, ids)
        try? FileManager.default.removeItem(at: backup)
    }

    // MARK: Spec §05 test case: the usage ledger

    struct UsageIDs {
        var firearm: FirearmID
        var duplicate: CaptureID
        var original: CaptureID
    }

    func runUsageCase(_ h: Harness) throws -> UsageIDs {
        let store = h.store!
        let f = try store.addFirearm(Firearm(displayName: "Target pistol", createdAt: h.now))
        try store.changeSetup(SetupChangeRequest(firearm: f, items: [.factoryFront, .factoryRear], name: "Factory", effectiveAt: at(9)))

        // A session records 50 rounds and two groups of 10.
        h.now = at(10)
        let session = try store.startSession(Session(startedAt: h.now, timeZoneID: chicago.identifier, createdAt: h.now))
        let g1 = try store.recordGroup(session: session.id, firearm: f.id, distance: ShootingDistance(15, .meters), expectedShots: 10, startedAt: at(10, 10))
        let g2 = try store.recordGroup(session: session.id, firearm: f.id, distance: ShootingDistance(15, .meters), expectedShots: 10, startedAt: at(10, 40))
        try store.setGroupRounds(g1.id, rounds: 10)
        try store.setGroupRounds(g2.id, rounds: 10)

        // A duplicate photo contributes zero.
        let original = try store.ingestPhoto(photo("g1"), source: .camera, capturedAt: at(10, 12), session: session.id, groups: [g1.id])
        let duplicate = try store.ingestPhoto(photo("g1"), source: .photos, capturedAt: at(10, 12), session: session.id, groups: [g1.id])
        #expect(duplicate.duplicateOf == original.id)

        // After confirmation, add 30 unscored rounds.
        h.now = at(12)
        #expect(try store.reconcile(session: session.id, firearm: f.id, statedTotal: 50) == .residual(30, hasUnknownEntries: false))
        try store.confirmResidual(session: session.id, firearm: f.id, rounds: 30, at: at(11, 55))
        #expect(try store.reconcile(session: session.id, firearm: f.id, statedTotal: 50) == .balanced)
        try store.endSession(session.id, at: at(12))
        #expect(try store.recordedRounds(firearm: f.id).total == 50)

        // A cleaning after the session resets the since-cleaning count to zero.
        h.now = at(14)
        try store.logCare(CareEvent(firearmID: f.id, kind: .cleaned, performed: .exact(at(14), timeZone: chicago), createdAt: h.now))
        #expect(try store.sinceCleaning(firearm: f.id).rounds?.total == 0)

        // Twelve later rounds bring it to 12.
        h.now = at(10, day: 16)
        try store.addUsage(UsageEntry(firearmID: f.id, source: .unscored, rounds: 12, time: .exact(h.now, timeZone: chicago), createdAt: h.now))

        // Importing an earlier session changes the historical total only.
        let earlier = try store.startSession(Session(startedAt: at(10, day: 7), endedAt: at(12, day: 7), timeZoneID: chicago.identifier, createdAt: h.now))
        try store.addUsage(UsageEntry(firearmID: f.id, sessionID: earlier.id, source: .unscored, rounds: 100, time: .day(at(10, day: 7), timeZone: chicago), createdAt: h.now))
        return UsageIDs(firearm: f.id, duplicate: duplicate.id, original: original.id)
    }

    func verifyUsageCase(_ store: CentroidStore, _ ids: UsageIDs) throws {
        let recorded = try store.recordedRounds(firearm: ids.firearm)
        #expect(recorded.total == 50 + 12 + 100)
        #expect(recorded.recordedDescription == "162 recorded")
        let since = try store.sinceCleaning(firearm: ids.firearm)
        #expect(since.rounds?.total == 12)
        #expect(since.needsOrdering.isEmpty)
        #expect(since.lastCleaning?.performed.instant == at(14))
        #expect(try store.capture(ids.duplicate)?.duplicateOf == ids.original)
        #expect(try store.usage(firearm: ids.firearm).filter { $0.source == .group }.count == 2)
    }

    @Test("Usage ledger: 50 rounds, two groups, residual, duplicate, cleaning, backfill — after restart and restore")
    func usageCase() throws {
        let h = try Harness()
        let ids = try runUsageCase(h)
        try verifyUsageCase(h.store, ids)

        try h.restart()
        try verifyUsageCase(h.store, ids)

        let backup = h.tempDirectory("backup")
        try h.store.writeBackup(to: backup)
        let device = try Harness.freshDevice(start: h.now)
        try device.store.restore(from: backup)
        try verifyUsageCase(device.store, ids)
        try? FileManager.default.removeItem(at: backup)
    }
}
