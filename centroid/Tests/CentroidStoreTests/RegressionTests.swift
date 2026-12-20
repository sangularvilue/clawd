import CentroidCore
import CentroidMeasure
import Foundation
import Testing
@testable import CentroidStore

/// Spec §10 "Required regression tests", plus the storage guarantees they rely on.
@Suite("Required regression tests")
struct RegressionTests {
    @Test("Changing a grip, moving an accessory, renaming a firearm and archiving it leave old scorecards intact")
    func oldScorecardsIntact() throws {
        let h = try Harness()
        let store = h.store!
        var mark = try store.addFirearm(Firearm(displayName: "Mark I"))
        let carbine = try store.addFirearm(Firearm(displayName: "Carbine"))
        var dot = try store.addAccessory(Accessory(category: "optic", label: "Red dot"))
        try store.changeSetup(SetupChangeRequest(firearm: mark, items: [.originalGrips, .accessory(.optic, dot)], name: "Dot", effectiveAt: at(9)))
        try store.changeSetup(SetupChangeRequest(firearm: carbine, items: [.factoryFront], name: "Irons", effectiveAt: at(9)))
        let session = try store.startSession(Session(startedAt: at(10), timeZoneID: chicago.identifier))
        let g = try store.recordGroup(session: session.id, firearm: mark.id, distance: ShootingDistance(25, .meters), startedAt: at(10))
        try store.accept(try store.addAnalysis(group: g.id, capture: nil, observations: shots([(1, 1), (-1, -1)])).id, replacing: nil)
        let before = try store.scorecard(g.id)

        // Change the grip.
        h.now = at(11)
        try store.changeSetup(SetupChangeRequest(firearm: mark, items: [.walnutGrips, .accessory(.optic, dot)], name: "Walnut", effectiveAt: h.now))
        // Relabel the accessory, then move it to another firearm (with confirmation).
        dot.label = "Red dot (old mount)"
        try store.updateAccessory(dot)
        h.now = at(12)
        let move = SetupChangeRequest(firearm: carbine, items: [.factoryFront, .accessory(.optic, dot)], name: "Dot", effectiveAt: h.now)
        #expect(throws: StoreError.self) { try store.changeSetup(move) }
        var confirmed = move
        confirmed.confirmCloseConflicts = true
        let plan = try store.changeSetup(confirmed)
        #expect(plan.closures.map(\.firearmID) == [mark.id])
        #expect(try store.activeRevision(for: mark.id)?.items.first { $0.slot == .optic }?.state == .absent)
        // Rename and archive the firearm.
        mark.displayName = "Old faithful"
        try store.updateFirearm(mark)
        try store.archiveFirearm(mark.id, status: .sold)
        try h.restart()

        let after = try h.store.scorecard(g.id)
        #expect(after.setup == before.setup)
        #expect(after.components == before.components)
        #expect(after.components.contains("optic: Red dot"))
        #expect(after.firearmLabel == "Mark I")
        #expect(after.currentFirearmName == "Old faithful")
        #expect(after.evaluation == before.evaluation)
        #expect(try h.store.firearms().map(\.displayName) == ["Carbine"])
        #expect(try h.store.firearms(includeArchived: true).count == 2)
        // The optic's history keeps both assignments.
        let intervals = Installations.intervals(for: dot.id, in: try h.store.allSetupHistories())
        #expect(intervals.map(\.firearmID) == [mark.id, carbine.id])
    }

    @Test("A retroactive correction changes only selected groups; undo restores each original revision")
    func retroactiveCorrection() throws {
        let h = try Harness()
        let store = h.store!
        let mark = try store.addFirearm(Firearm(displayName: "Mark I"))
        let a = try store.changeSetup(SetupChangeRequest(firearm: mark, items: [.originalGrips], name: "A", effectiveAt: at(9))).revisions[0]
        let b = try store.changeSetup(SetupChangeRequest(firearm: mark, items: [.walnutGrips], name: "B", effectiveAt: at(9, day: 1))).revisions[0]
        let session = try store.startSession(Session(startedAt: at(10), timeZoneID: chicago.identifier))
        let groups = try (0..<3).map { i in
            try store.recordGroup(session: session.id, firearm: mark.id, distance: nil, startedAt: at(10 + i), setup: .revision(a.id))
        }
        try store.setGroupRounds(groups[1].id, rounds: 10)

        let batch = try store.correctSetups([groups[1].id: .revision(b.id), groups[2].id: .mixed])
        #expect(try store.group(groups[0].id)?.setup == .revision(a.id))
        #expect(try store.group(groups[1].id)?.setup == .revision(b.id))
        #expect(try store.group(groups[2].id)?.setup == .mixed)
        #expect(try store.usage(firearm: mark.id).first?.setupRevisionID == b.id)
        let log = try store.auditEvents(batch: batch)
        #expect(log.count == 2)
        #expect(log.allSatisfy { $0.before != nil && $0.after != nil && $0.actor == "user" })

        try h.restart()
        let reversal = try h.store.undo(batch)
        for g in groups { #expect(try h.store.group(g.id)?.setup == .revision(a.id)) }
        #expect(try h.store.usage(firearm: mark.id).first?.setupRevisionID == a.id)
        #expect(try h.store.auditEvents(batch: reversal).allSatisfy { $0.undoes == batch })

        // Undoing again would overwrite newer values, so it is refused and changes nothing.
        do {
            try h.store.undo(batch)
            Issue.record("Undo applied twice")
        } catch StoreError.undoConflict(let entity) {
            #expect([groups[1].id.description, groups[2].id.description].contains(entity))
        }
        for g in groups { #expect(try h.store.group(g.id)?.setup == .revision(a.id)) }
    }

    @Test("A 10-yard entry remains distinct from 10 meters; unknown distance stays out of distance charts")
    func distances() throws {
        let h = try Harness()
        let store = h.store!
        let f = try store.addFirearm(Firearm(displayName: "Pistol"))
        let s = try store.startSession(Session(startedAt: at(10), timeZoneID: chicago.identifier))
        try store.recordGroup(session: s.id, firearm: f.id, distance: ShootingDistance(10, .yards), startedAt: at(10))
        try store.recordGroup(session: s.id, firearm: f.id, distance: ShootingDistance(10, .meters), startedAt: at(11))
        try store.recordGroup(session: s.id, firearm: f.id, distance: nil, startedAt: at(12))
        try h.restart()

        let groups = try h.store.allGroups()
        #expect(groups.map { $0.distance?.label } == ["10 yd", "10 m", nil])
        let yards = GroupFilter.at(ShootingDistance(10, .yards)!, groups)
        #expect(yards.included.count == 1)
        #expect(yards.excludedOtherDistance == 1)
        #expect(yards.excludedUnknownDistance == 1)
    }

    @Test("Reopening an interrupted batch import creates no duplicates")
    func interruptedImport() throws {
        let h = try Harness()
        struct Interrupted: Error {}
        let job = UUID()
        var failOnce = true
        func items() -> [BatchImportItem] {
            (1...3).map { i in
                BatchImportItem(sourceKey: "asset-\(i)", captureTimes: [at(9 + i)]) {
                    if i == 2 && failOnce { failOnce = false; throw Interrupted() }
                    return photo("batch-\(i)")
                }
            }
        }
        #expect(throws: Interrupted.self) { try h.store.importBatch(jobID: job, items: items()) }
        #expect(try h.store.allCaptures().count == 1)

        try h.restart()
        let resumed = try h.store.importBatch(jobID: job, items: items())
        #expect(resumed.alreadyImported == 1)
        #expect(resumed.imported.count == 2)
        let again = try h.store.importBatch(jobID: job, items: items())
        #expect(again.alreadyImported == 3 && again.imported.isEmpty)
        #expect(try h.store.allCaptures().count == 3)
        #expect(try h.store.media.allFileNames().count == 3)
        #expect(try h.store.allCaptures().allSatisfy { $0.duplicateOf == nil && $0.source == .batchImport })
    }

    @Test("Rescoring never adds usage; reanalysis keeps the earlier result")
    func rescoring() throws {
        let h = try Harness()
        let store = h.store!
        let f = try store.addFirearm(Firearm(displayName: "Pistol"))
        let s = try store.startSession(Session(startedAt: at(10), timeZoneID: chicago.identifier))
        let g = try store.recordGroup(session: s.id, firearm: f.id, distance: ShootingDistance(25, .yards), expectedShots: 5, startedAt: at(10))
        try store.setGroupRounds(g.id, rounds: 5)
        let first = try store.addAnalysis(group: g.id, capture: nil, observations: shots([(0, 0), (1, 1), (2, 2), (3, 3), (4, 4)]))
        try store.accept(first.id, replacing: nil)

        // A detector proposes six holes; the user accepts it anyway.
        let second = try store.addAnalysis(group: g.id, capture: nil, algorithm: "detector", algorithmVersion: "0.3", basedOn: first.id,
                                           observations: shots([(0, 0), (1, 1), (2, 2), (3, 3), (4, 4), (5, 5)]))
        try store.accept(second.id, replacing: first.id)
        try store.setGroupRounds(g.id, rounds: 5)

        #expect(try store.recordedRounds(firearm: f.id).total == 5)
        #expect(try store.usage(firearm: f.id).count == 1)
        #expect(try store.scorecard(g.id).evaluation.countDiscrepancy == 1)
        #expect(try store.analyses(group: g.id).map(\.state) == [.superseded, .accepted])
    }

    @Test("Concurrent edits to one accepted result offer a choice and keep both")
    func concurrentEdits() throws {
        let h = try Harness()
        let store = h.store!
        let f = try store.addFirearm(Firearm(displayName: "Pistol"))
        let s = try store.startSession(Session(startedAt: at(10), timeZoneID: chicago.identifier))
        let g = try store.recordGroup(session: s.id, firearm: f.id, distance: nil, startedAt: at(10))
        let base = try store.addAnalysis(group: g.id, capture: nil, observations: shots([(0, 0)]))
        try store.accept(base.id, replacing: nil)

        let mine = try store.addAnalysis(group: g.id, capture: nil, basedOn: base.id, observations: shots([(0, 0), (1, 0)]))
        let theirs = try store.addAnalysis(group: g.id, capture: nil, basedOn: base.id, observations: shots([(0, 0), (0, 1)]))
        try store.accept(mine.id, replacing: base.id)
        #expect(throws: StoreError.analysisConflict(current: mine.id, candidate: theirs.id)) {
            try store.accept(theirs.id, replacing: base.id)
        }
        #expect(try store.acceptedAnalysis(group: g.id)?.id == mine.id)
        #expect(try store.analyses(group: g.id).count == 3)
        // The user chooses theirs explicitly.
        try store.accept(theirs.id, replacing: mine.id)
        #expect(try store.analyses(group: g.id).map(\.state) == [.superseded, .superseded, .accepted])
    }

    @Test("A partial cleaning, an inspection and a reminder dismissal leave the full-cleaning date unchanged")
    func cleaningDate() throws {
        let h = try Harness()
        let store = h.store!
        let f = try store.addFirearm(Firearm(displayName: "Rifle"))
        let scope = try store.addAccessory(Accessory(category: "optic", label: "Scope"))
        let full = try store.logCare(CareEvent(firearmID: f.id, kind: .cleaned, performed: .exact(at(9), timeZone: chicago)))
        try store.logCare(CareEvent(firearmID: f.id, kind: .cleaned, scope: .partial, performed: .exact(at(11), timeZone: chicago), notes: "Barrel only"))
        try store.logCare(CareEvent(firearmID: f.id, accessoryIDs: [scope.id], kind: .cleaned, scope: .accessoriesOnly, performed: .exact(at(12), timeZone: chicago)))
        try store.logCare(CareEvent(firearmID: f.id, kind: .inspected, performed: .exact(at(13), timeZone: chicago)))
        let reminder = try store.addReminder(Reminder(firearmID: f.id, basis: .date(at(8))))
        try store.acknowledgeReminder(reminder.id)
        try h.restart()

        #expect(try h.store.sinceCleaning(firearm: f.id).lastCleaning?.id == full.id)
        #expect(try h.store.reminders().first?.state == .acknowledged(at: at(9)))
    }

    @Test("A standard export contains no private serials, location metadata or private attachments")
    func standardExportIsPrivate() throws {
        let h = try Harness()
        let store = h.store!
        let serial = "00-4417-B"
        let f = try store.addFirearm(Firearm(displayName: "Pistol", notes: "Inherited from family"))
        let receipt = try store.addPrivateAttachment(Data("RECEIPT seller=Hometown Arms".utf8))
        try store.setPrivateDetails(PrivateDetails(serial: serial, seller: "Hometown Arms", receiptMediaIDs: [receipt]), for: f.id)
        try store.addEquipmentPhoto(photo("equipment"), firearm: f.id, caption: "Left side", makeCover: true)
        let s = try store.startSession(Session(startedAt: at(10), timeZoneID: chicago.identifier, venue: "Riverside Range, Lane 4", notes: "Windy"))
        let g = try store.recordGroup(session: s.id, firearm: f.id, distance: ShootingDistance(25, .yards), ammunition: "=HYPERLINK(\"x\")", startedAt: at(10))
        try store.accept(try store.addAnalysis(group: g.id, capture: nil, observations: shots([(-3, 0), (3, 0)])).id, replacing: nil)
        try store.setGroupRounds(g.id, rounds: 2)

        let csv = try store.exportCSV()
        let all = [csv.groups, csv.observations, csv.usage, csv.care].joined(separator: "\n")
        for secret in [serial, "Hometown Arms", "Riverside Range", "Windy", "Inherited", "Left side", receipt.description] {
            #expect(!all.contains(secret), "export contains \(secret)")
        }
        #expect(csv.groups.contains(g.id.description))
        #expect(csv.groups.contains("'=HYPERLINK"))
        #expect(csv.groups.contains(",6.000,"))

        // The serial is sealed at rest, and a standard backup carries none of it.
        let raw = try Data(contentsOf: store.directory.appendingPathComponent("centroid.sqlite"))
            + ((try? Data(contentsOf: store.directory.appendingPathComponent("centroid.sqlite-wal"))) ?? Data())
        #expect(raw.range(of: Data(serial.utf8)) == nil)
        let backup = h.tempDirectory("standard")
        try store.writeBackup(to: backup)
        let files = try FileManager.default.subpathsOfDirectory(atPath: backup.path)
        for file in files {
            let data = (try? Data(contentsOf: backup.appendingPathComponent(file))) ?? Data()
            #expect(data.range(of: Data(serial.utf8)) == nil)
            #expect(data.range(of: Data("RECEIPT".utf8)) == nil)
        }
        try? FileManager.default.removeItem(at: backup)
    }

    @Test("A restored private backup reproduces the original equipment timeline")
    func privateBackup() throws {
        let h = try Harness()
        let store = h.store!
        let f = try store.addFirearm(Firearm(displayName: "Rifle"))
        let scope = try store.addAccessory(Accessory(category: "optic", label: "Scope A"))
        let receipt = try store.addPrivateAttachment(Data("RECEIPT".utf8))
        try store.setPrivateDetails(PrivateDetails(serial: "007123", price: Money(minorUnits: 89_900, currency: "USD"), receiptMediaIDs: [receipt]), for: f.id)
        try store.setPrivateDetails(PrivateDetails(serial: "SC-0001"), for: scope.id)
        try store.changeSetup(SetupChangeRequest(firearm: f, items: [.factoryFront], name: "Irons", effectiveAt: at(9)))
        try store.changeSetup(SetupChangeRequest(firearm: f, items: [.accessory(.optic, scope)], name: "Scoped", effectiveAt: at(9, day: 20)))
        try store.changeSetup(SetupChangeRequest(firearm: f, items: [.factoryFront], name: "Irons", effectiveAt: at(9, day: 27)))
        let timeline = try store.setupHistory(for: f.id)

        let backup = h.tempDirectory("private")
        #expect(throws: StoreError.self) { try store.writeBackup(to: backup, includePrivate: true, passphrase: "short") }
        try store.writeBackup(to: backup, includePrivate: true, passphrase: "correct horse battery")
        let json = try Data(contentsOf: backup.appendingPathComponent("backup.json"))
        #expect(json.range(of: Data("007123".utf8)) == nil)

        let device = try Harness.freshDevice(start: h.now)
        #expect(throws: StoreError.wrongPassphrase) { try device.store.restore(from: backup, passphrase: "wrong passphrase") }
        #expect(try device.store.firearms().isEmpty)
        try device.store.restore(from: backup, passphrase: "correct horse battery")
        try device.restart()

        let restored = try device.store.setupHistory(for: f.id)
        #expect(restored == timeline)
        #expect(restored.revisions.map(\.combinationKey) == timeline.revisions.map(\.combinationKey))
        #expect(try device.store.privateDetails(for: f.id)?.serial == "007123")
        #expect(try device.store.privateDetails(for: scope.id)?.serial == "SC-0001")
        #expect(try device.store.mediaData(receipt) == Data("RECEIPT".utf8))
        #expect(Installations.intervals(for: scope.id, in: try device.store.allSetupHistories()).count == 1)
        try? FileManager.default.removeItem(at: backup)
    }

    @Test("Without the camera, import still works; without notifications, reminders still show; capture survives a forced quit")
    func degradedPermissions() throws {
        let h = try Harness()
        let f = try h.store.addFirearm(Firearm(displayName: "Pistol"))
        // Camera denied: the Photos import path stands alone.
        let imported = try h.store.ingestPhoto(photo("from-library"), source: .photos, capturedAt: at(8))
        #expect(imported.source == .photos)
        // Notifications denied: reminders are evaluated in the app.
        try h.store.addReminder(Reminder(firearmID: f.id, basis: .date(at(8))))
        #expect(try h.store.dueReminders().count == 1)

        // Forced quit straight after the shutter: a second process opens the same files
        // while the first never closed its connection.
        let crashed = h.store!
        let captured = try crashed.ingestPhoto(photo("at-the-range"), source: .camera, capturedAt: at(10))
        let relaunched = try CentroidStore(directory: h.directory, keys: h.keys)
        #expect(try relaunched.reviewQueue().map(\.id).contains(captured.id))
        #expect(try relaunched.originalData(of: captured.id) == photo("at-the-range"))
        _ = crashed
    }
}

@Suite("Storage guarantees")
struct StorageTests {
    @Test("A group entered later pins the setup in effect when it was shot, not the latest one")
    func backfilledGroupPinsHistoricalSetup() throws {
        let h = try Harness(start: at(9, day: 20))
        let f = try h.store.addFirearm(Firearm(displayName: "Pistol"))
        let a = try h.store.changeSetup(SetupChangeRequest(firearm: f, items: [.originalGrips], name: "A", effectiveAt: at(9, day: 1))).revisions[0]
        let b = try h.store.changeSetup(SetupChangeRequest(firearm: f, items: [.walnutGrips], name: "B", effectiveAt: at(9, day: 10))).revisions[0]
        let s = try h.store.startSession(Session(startedAt: at(10, day: 5), timeZoneID: chicago.identifier))
        let old = try h.store.recordGroup(session: s.id, firearm: f.id, distance: nil, startedAt: at(10, day: 5))
        let recent = try h.store.recordGroup(session: s.id, firearm: f.id, distance: nil, startedAt: at(10, day: 15))
        #expect(old.setup == .revision(a.id))
        #expect(recent.setup == .revision(b.id))
    }

    @Test("An accessory cannot be backdated onto a firearm while history shows it elsewhere")
    func historicalAccessoryConflict() throws {
        let h = try Harness(start: at(9, day: 20))
        let pistol = try h.store.addFirearm(Firearm(displayName: "Pistol"))
        let carbine = try h.store.addFirearm(Firearm(displayName: "Carbine"))
        let light = try h.store.addAccessory(Accessory(category: "light", label: "Light"))
        try h.store.changeSetup(SetupChangeRequest(firearm: pistol, items: [.accessory(.light, light)], name: "Light", effectiveAt: at(9, day: 1)))
        try h.store.changeSetup(SetupChangeRequest(firearm: pistol, items: [SetupItem(slot: .light, state: .absent, label: "None")], name: "Bare", effectiveAt: at(9, day: 5)))
        try h.store.changeSetup(SetupChangeRequest(firearm: carbine, items: [.factoryFront], name: "Irons", effectiveAt: at(9, day: 1)))
        var request = SetupChangeRequest(firearm: carbine, items: [.factoryFront, .accessory(.light, light)], name: "Light", effectiveAt: at(9, day: 3))
        request.confirmCloseConflicts = true
        do {
            try h.store.changeSetup(request)
            Issue.record("Backdated overlap was accepted")
        } catch StoreError.planning(.historicalConflict(let intervals)) {
            #expect(intervals.map(\.firearmID) == [pistol.id])
        }
        // From day 5 on the light was free, so the same change dated day 6 is fine.
        request.effectiveAt = at(9, day: 6)
        #expect(try h.store.changeSetup(request).closures.isEmpty)
    }

    @Test("Every CSV row has as many fields as its header")
    func csvShape() throws {
        let h = try Harness()
        let f = try h.store.addFirearm(Firearm(displayName: "Pistol, \"Target\""))
        try h.store.changeSetup(SetupChangeRequest(firearm: f, items: [.originalGrips, .factoryFront], name: "A", effectiveAt: at(9)))
        let s = try h.store.startSession(Session(startedAt: at(10), timeZoneID: chicago.identifier))
        let g = try h.store.recordGroup(session: s.id, firearm: f.id, distance: ShootingDistance(7.5, .meters), ammunition: "Match, 40 gr", startedAt: at(10))
        try h.store.accept(try h.store.addAnalysis(group: g.id, capture: nil, target: PrintedTemplate.tenRing, rule: .edgeV1, holeDiameterMM: 5.6, observations: shots([(1, 2)])).id, replacing: nil)
        try h.store.setGroupRounds(g.id, rounds: 1)
        try h.store.logCare(CareEvent(firearmID: f.id, kind: .cleaned, performed: .exact(at(12))))
        let csv = try h.store.exportCSV()
        for table in [csv.groups, csv.observations, csv.usage, csv.care] {
            let rows = parseCSV(table)
            #expect(rows.count >= 2)
            #expect(rows.allSatisfy { $0.count == rows[0].count })
        }
        let groups = parseCSV(csv.groups)
        let header = groups[0]
        let row = groups[1]
        #expect(row[try #require(header.firstIndex(of: "firearm_label"))] == "Pistol, \"Target\"")
        #expect(row[try #require(header.firstIndex(of: "distance_unit"))] == "m")
        #expect(row[try #require(header.firstIndex(of: "distance_entered"))] == "7.5")
        #expect(row[try #require(header.firstIndex(of: "score"))] == "10")
    }


    @Test("Setup revisions, observations and the audit log cannot be edited in place")
    func immutability() throws {
        let h = try Harness()
        let f = try h.store.addFirearm(Firearm(displayName: "Pistol"))
        let r = try h.store.changeSetup(SetupChangeRequest(firearm: f, items: [.originalGrips], name: "A", effectiveAt: at(9))).revisions[0]
        #expect(throws: SQLiteError.self) { try h.store.db.run("UPDATE setup_revision SET name = 'x' WHERE id = ?", r.id.uuid) }
        #expect(throws: SQLiteError.self) { try h.store.db.run("UPDATE setup_item SET label = 'x'") }
        let s = try h.store.startSession(Session(startedAt: at(10), timeZoneID: chicago.identifier))
        let g = try h.store.recordGroup(session: s.id, firearm: f.id, distance: nil, startedAt: at(10))
        try h.store.addAnalysis(group: g.id, capture: nil, observations: shots([(0, 0)]))
        #expect(throws: SQLiteError.self) { try h.store.db.run("UPDATE observation SET target_x = 9") }
        try h.store.correctSetups([g.id: .mixed])
        #expect(throws: SQLiteError.self) { try h.store.db.run("UPDATE audit_event SET actor = 'x'") }
    }

    @Test("Rounds for a group are stored once; a second count corrects it")
    func oneUsagePerGroup() throws {
        let h = try Harness()
        let f = try h.store.addFirearm(Firearm(displayName: "Pistol"))
        let s = try h.store.startSession(Session(startedAt: at(10), timeZoneID: chicago.identifier))
        let g = try h.store.recordGroup(session: s.id, firearm: f.id, distance: nil, startedAt: at(10))
        let first = try h.store.setGroupRounds(g.id, rounds: 10)
        let second = try h.store.setGroupRounds(g.id, rounds: 12)
        #expect(first.id == second.id)
        #expect(try h.store.recordedRounds(firearm: f.id).total == 12)
        #expect(throws: SQLiteError.self) {
            try h.store.db.run(
                "INSERT INTO usage_entry (id, firearm_id, group_id, source, rounds, quality, time, time_precision, time_zone, created_at) VALUES (?,?,?,?,?,?,?,?,?,?)",
                UUID(), f.id.uuid, g.id.uuid, "group", 5, "exact", at(10), "exact", "UTC", at(10)
            )
        }
    }

    @Test("A group cannot pin another firearm's setup")
    func pinnedRevisionMatchesFirearm() throws {
        let h = try Harness()
        let a = try h.store.addFirearm(Firearm(displayName: "A"))
        let b = try h.store.addFirearm(Firearm(displayName: "B"))
        let rb = try h.store.changeSetup(SetupChangeRequest(firearm: b, items: [.originalGrips], name: "B", effectiveAt: at(9))).revisions[0]
        let s = try h.store.startSession(Session(startedAt: at(10), timeZoneID: chicago.identifier))
        #expect(throws: SQLiteError.self) {
            try h.store.recordGroup(session: s.id, firearm: a.id, distance: nil, startedAt: at(10), setup: .revision(rb.id))
        }
    }

    @Test("Only a display name is required; blank names are refused")
    func names() throws {
        let h = try Harness()
        #expect(throws: StoreError.self) { try h.store.addFirearm(Firearm(displayName: "  ")) }
        let f = try h.store.addFirearm(Firearm(displayName: "Unknown revolver"))
        #expect(try h.store.firearm(f.id)?.manufacturer == nil)
        #expect(try h.store.privateDetails(for: f.id) == nil)
    }

    @Test("An unassigned target is a valid record")
    func unassignedTarget() throws {
        let h = try Harness()
        let s = try h.store.startSession(Session(startedAt: at(10), timeZoneID: chicago.identifier))
        let g = try h.store.recordGroup(session: s.id, firearm: nil, distance: nil, startedAt: at(10))
        try h.store.ingestPhoto(photo("loose"), source: .camera, capturedAt: at(10), session: s.id, groups: [g.id])
        let card = try h.store.scorecard(g.id)
        #expect(card.group.setup == .unknown)
        #expect(card.group.status == .awaitingReview)
    }

    @Test("A database from a newer version of the app is refused, not damaged")
    func newerSchema() throws {
        let h = try Harness()
        #expect(h.store.schemaVersion == Schema.migrations.count)
        try h.store.db.setUserVersion(99)
        #expect(throws: StoreError.newerDatabase(found: 99, supported: Schema.migrations.count)) {
            try CentroidStore(directory: h.directory, keys: h.keys)
        }
    }

    @Test("Private details are sealed to their record")
    func sealedContext() throws {
        let h = try Harness()
        let a = try h.store.addFirearm(Firearm(displayName: "A"))
        let b = try h.store.addFirearm(Firearm(displayName: "B"))
        try h.store.setPrivateDetails(PrivateDetails(serial: "A-1"), for: a.id)
        // Copying A's sealed blob onto B must not decrypt as B's.
        try h.store.db.run("INSERT INTO firearm_private (firearm_id, sealed, updated_at) SELECT ?, sealed, updated_at FROM firearm_private WHERE firearm_id = ?", b.id.uuid, a.id.uuid)
        #expect(throws: (any Error).self) { try h.store.privateDetails(for: b.id) }
        #expect(PrivateDetails(serial: "00123").maskedSerial == "•••23")
    }
}

/// A minimal RFC 4180 reader for checking exports.
func parseCSV(_ text: String) -> [[String]] {
    var rows: [[String]] = [], row: [String] = [], field = ""
    var quoted = false
    var chars = Array(text)[...]
    while let c = chars.popFirst() {
        if quoted {
            if c == "\"" {
                if chars.first == "\"" { field.append("\""); chars.removeFirst() } else { quoted = false }
            } else { field.append(c) }
        } else if c == "\"" { quoted = true }
        else if c == "," { row.append(field); field = "" }
        else if c == "\r\n" || c == "\n" { row.append(field); rows.append(row); row = []; field = "" }
        else { field.append(c) }
    }
    if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
    return rows
}
