import CentroidCore
import CentroidMeasure
import Foundation
import Testing
@testable import CentroidStore

@Suite("Course of fire")
struct FireTypeTests {
    @Test("Typed names find the standard kinds and keep one spelling per custom tag")
    func names() {
        #expect(FireType(named: "rapid") == .rapid)
        #expect(FireType(named: " Timed fire ") == .timed)
        #expect(FireType(named: "SLOW FIRE") == .slow)
        #expect(FireType(named: "   ") == nil)
        #expect(FireType(named: "Sustained") == .custom("Sustained"))
        #expect(FireType(named: "sustained", matching: [.custom("Sustained")]) == .custom("Sustained"))
        for t: FireType in [.slow, .timed, .rapid, .custom("Stage 3: rapid")] {
            #expect(FireType(storageKey: t.storageKey) == t)
        }
        #expect(FireType(storageKey: "custom:") == nil)
        #expect(FireType(storageKey: "fast") == nil)
    }

    @Test("Groups keep their course of fire and time limit, and can be retagged")
    func roundTrip() throws {
        let h = try Harness()
        let s = try h.store.startSession(Session(startedAt: at(10), timeZoneID: chicago.identifier))
        let timed = try h.store.recordGroup(session: s.id, firearm: nil, distance: ShootingDistance(25, .yards),
                                            fireType: .timed, timeLimit: 20, startedAt: at(10))
        try h.store.recordGroup(session: s.id, firearm: nil, distance: nil, fireType: .custom("Sustained"), startedAt: at(11))
        try h.store.recordGroup(session: s.id, firearm: nil, distance: nil, startedAt: at(12))
        try h.restart()

        var g = try #require(try h.store.group(timed.id))
        #expect(g.fireType == .timed)
        #expect(g.timeLimit == 20)
        #expect(try h.store.suggestedDefaults()?.fireType == nil)
        #expect(try h.store.fireTypesUsed() == [.timed, .custom("Sustained")])

        g.fireType = .rapid
        g.timeLimit = 10
        try h.store.updateGroupDetails(g)
        #expect(try h.store.group(timed.id)?.fireType == .rapid)
        #expect(try h.store.group(timed.id)?.timeLimit == 10)
    }

    @Test("The database refuses a time limit of zero or an unknown fire type")
    func constraints() throws {
        let h = try Harness()
        let s = try h.store.startSession(Session(startedAt: at(10), timeZoneID: chicago.identifier))
        #expect(throws: (any Error).self) {
            try h.store.recordGroup(session: s.id, firearm: nil, distance: nil, timeLimit: 0, startedAt: at(10))
        }
        let g = try h.store.recordGroup(session: s.id, firearm: nil, distance: nil, startedAt: at(10))
        #expect(throws: (any Error).self) {
            try h.store.db.run("UPDATE shot_group SET fire_type = 'fast' WHERE id = ?", g.id.uuid)
        }
        #expect(throws: (any Error).self) {
            try h.store.db.run("UPDATE shot_group SET fire_type = 'custom:' WHERE id = ?", g.id.uuid)
        }
    }

    @Test("A journal saved before fire tags opens with every group untagged")
    func migratesVersionOne() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("centroid-tests-v1-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let sessionID = SessionID(), groupID = GroupID()
        do {
            let db = try Database(path: directory.appendingPathComponent("centroid.sqlite").path)
            try db.transaction {
                try db.execute(Schema.v1)
                try db.setUserVersion(1)
            }
            try db.run("INSERT INTO session (id, started_at, time_zone, kind, created_at) VALUES (?, ?, ?, 'practice', ?)",
                       sessionID.uuid, at(10), chicago.identifier, at(10))
            try db.run("""
                INSERT INTO shot_group (id, session_id, setup_state, distance_value, distance_unit, distance_m, status, started_at, created_at)
                VALUES (?, ?, 'unknown', 25, 'yd', 22.86, 'open', ?, ?)
                """, groupID.uuid, sessionID.uuid, at(10), at(10))
        }

        let store = try CentroidStore(directory: directory, keys: EphemeralKeyProvider())
        #expect(store.schemaVersion == Schema.migrations.count)
        var g = try #require(try store.group(groupID))
        #expect(g.fireType == nil)
        #expect(g.timeLimit == nil)
        #expect(g.distance == ShootingDistance(25, .yards))
        g.fireType = .slow
        try store.updateGroupDetails(g)
        #expect(try store.group(groupID)?.fireType == .slow)
    }

    @Test("Exports and backups carry the course of fire")
    func exportAndBackup() throws {
        let h = try Harness()
        let s = try h.store.startSession(Session(startedAt: at(10), timeZoneID: chicago.identifier))
        let g = try h.store.recordGroup(session: s.id, firearm: nil, distance: nil, fireType: .rapid, timeLimit: 10, startedAt: at(10))
        let rows = parseCSV(try h.store.exportCSV().groups)
        let header = rows[0]
        #expect(rows[1][try #require(header.firstIndex(of: "fire_type"))] == "Rapid fire")
        #expect(rows[1][try #require(header.firstIndex(of: "time_limit_s"))] == "10.000")

        let backup = h.tempDirectory("backup")
        defer { try? FileManager.default.removeItem(at: backup) }
        try h.store.writeBackup(to: backup)
        let other = try Harness.freshDevice(start: at(9))
        try other.store.restore(from: backup)
        let restored = try #require(try other.store.group(g.id))
        #expect(restored.fireType == .rapid)
        #expect(restored.timeLimit == 10)
    }
}
