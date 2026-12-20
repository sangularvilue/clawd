import CentroidCore
import CentroidMeasure
import Foundation
import Testing
@testable import CentroidStore

@Suite("App queries")
struct AppQueryTests {
    @Test("An unassigned target can be organized at home: the setup in effect when it was shot is pinned")
    func assignLater() throws {
        let h = try Harness(start: at(20))
        let f = try h.store.addFirearm(Firearm(displayName: "Mark I"))
        let a = try h.store.changeSetup(SetupChangeRequest(firearm: f, items: [.originalGrips], name: "A", effectiveAt: at(9))).revisions[0]
        try h.store.changeSetup(SetupChangeRequest(firearm: f, items: [.walnutGrips], name: "B", effectiveAt: at(12)))
        let s = try h.store.startSession(Session(startedAt: at(10), timeZoneID: chicago.identifier))
        let g = try h.store.recordGroup(session: s.id, firearm: nil, distance: nil, startedAt: at(10, 30))
        let assigned = try h.store.assignFirearm(g.id, to: f.id)
        #expect(assigned.setup == .revision(a.id))
        #expect(assigned.firearmLabel == "Mark I")
        try h.store.setGroupRounds(g.id, rounds: 10)
        #expect(throws: StoreError.self) { try h.store.assignFirearm(g.id, to: nil) }
        let other = try h.store.addFirearm(Firearm(displayName: "Other"))
        let moved = try h.store.assignFirearm(g.id, to: other.id)
        #expect(moved.setup == .unknown)
        #expect(try h.store.usage(firearm: other.id).map(\.rounds) == [10])
        #expect(try h.store.usage(firearm: f.id).isEmpty)
        #expect(try h.store.auditEvents(entityID: g.id.description).count == 4)
    }

    @Test("Open sessions, session photos and group details")
    func queries() throws {
        let h = try Harness()
        let s = try h.store.startSession(Session(startedAt: at(10), timeZoneID: chicago.identifier))
        let done = try h.store.startSession(Session(startedAt: at(8), endedAt: at(9), timeZoneID: chicago.identifier))
        #expect(try h.store.openSessions().map(\.id) == [s.id])
        let g = try h.store.recordGroup(session: s.id, firearm: nil, distance: nil, startedAt: at(10))
        let loose = try h.store.ingestPhoto(photo("loose"), source: .camera, capturedAt: at(10, 5), session: s.id)
        let linked = try h.store.ingestPhoto(photo("linked"), source: .camera, capturedAt: at(10, 10), session: s.id, groups: [g.id])
        #expect(try h.store.captures(session: s.id).map(\.id) == [loose.id, linked.id])
        #expect(try h.store.groups(capture: linked.id).map(\.id) == [g.id])
        #expect(try h.store.captures(session: done.id).isEmpty)

        var edited = g
        edited.ammunition = "40 gr"
        edited.expectedShots = 10
        edited.aimPoint = TargetPoint(x: 0, y: 25)
        try h.store.updateGroupDetails(edited)
        let back = try #require(try h.store.group(g.id))
        #expect(back.ammunition == "40 gr" && back.expectedShots == 10 && back.aimPoint == TargetPoint(x: 0, y: 25))

        var session = s
        session.venue = "Club range"
        try h.store.updateSession(session)
        #expect(try h.store.session(s.id)?.venue == "Club range")
    }
}
