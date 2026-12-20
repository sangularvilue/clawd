import Foundation
import Testing
@testable import CentroidAppModel

@MainActor
@Suite struct FireTypeFlowTests {
    /// Captures and marks one calibrated group under the flow's current defaults.
    @discardableResult
    func shoot(_ f: Fixture, _ flow: SessionFlow, shots: [(Double, Double)]) throws -> ShotGroup {
        let saved = try #require(flow.capture(jpeg(UUID().uuidString), source: .camera, capturedAt: nil))
        let m = MarkingModel(app: f.app, group: saved.group, capture: saved.capture, imageSize: SquarePhoto.size)
        m.beginCalibration(.template(SquarePhoto.template, bull: 0))
        for p in SquarePhoto.markPixels { m.calibration?.place(p) }
        for (x, y) in shots { m.add(at: SquarePhoto.pixel(x, y)) }
        #expect(m.accept())
        f.advance(minutes: 5)
        return try #require(try f.app.store.group(saved.group.id))
    }

    @Test func fireTypeShowsAsAChipAndCarriesForward() throws {
        let f = try Fixture()
        let flow = SessionFlow(app: f.app)
        #expect(flow.chips.first { $0.kind == .fire }?.value == "Not set")
        flow.defaults.fireType = .timed
        flow.defaults.timeLimit = 20
        let chip = try #require(flow.chips.first { $0.kind == .fire })
        #expect(chip.value == "Timed fire · 20 s")
        #expect(chip.isSet)

        let first = try #require(flow.capture(jpeg("t1"), source: .camera, capturedAt: nil))
        #expect(first.group.fireType == .timed)
        #expect(first.group.timeLimit == 20)

        // A later group in the same session starts from the same course of fire.
        let resumed = SessionFlow(app: f.app)
        #expect(resumed.defaults.fireType == .timed)
        #expect(resumed.defaults.timeLimit == 20)

        // A second bull on the same photo uses the current defaults.
        resumed.defaults.fireType = .rapid
        resumed.defaults.timeLimit = 0
        #expect(resumed.defaults.timeLimit == nil)
        let second = try #require(resumed.addGroup(from: first.capture))
        #expect(second.fireType == .rapid)
        #expect(second.timeLimit == nil)

        // The next session suggests the last course of fire too.
        resumed.close()
        #expect(SessionFlow(app: f.app).defaults.fireType == .rapid)
    }

    @Test func customLabelsAreOfferedAgainAndMatchedWithoutSplitting() throws {
        let f = try Fixture()
        #expect(f.app.fireTypeChoices == FireType.standard)
        let flow = SessionFlow(app: f.app)
        flow.defaults.fireType = FireType(named: "Sustained", matching: f.app.fireTypeChoices)
        flow.capture(jpeg("s"), source: .camera, capturedAt: nil)
        #expect(f.app.fireTypeChoices == FireType.standard + [.custom("Sustained")])
        #expect(FireType(named: "sustained", matching: f.app.fireTypeChoices) == .custom("Sustained"))
    }

    @Test func groupDetailRetagsAndJournalFindsIt() throws {
        let f = try Fixture()
        let flow = SessionFlow(app: f.app)
        flow.defaults.distance = ShootingDistance(25, .yards)!
        let g = try shoot(f, flow, shots: [(0, 0), (2, 0)])

        let detail = GroupDetailModel(app: f.app, groupID: g.id)
        detail.refresh()
        detail.setFire(.rapid, timeLimit: 10)
        #expect(detail.group?.fireType == .rapid)
        #expect(detail.group?.timeLimit == 10)
        // Retagging is not a setup change.
        #expect(detail.group?.setup == g.setup)

        let journal = JournalModel(app: f.app)
        journal.refresh()
        let entry = try #require(journal.entries.first)
        #expect(entry.fireBadges == ["Rapid fire"])
        #expect(entry.groups[0].fire == "Rapid fire · 10 s")
        journal.query = "rapid"
        #expect(journal.filtered.count == 1)
        journal.query = "slow"
        #expect(journal.filtered.isEmpty)

        detail.setFire(nil, timeLimit: nil)
        #expect(detail.group?.fireType == nil)
    }

    @Test func analyticsFiltersByCourseOfFireAndCountsWhatItLeavesOut() throws {
        let f = try Fixture()
        let pistol = f.firearm()
        let flow = SessionFlow(app: f.app)
        flow.defaults = CaptureDefaults(firearmID: pistol.id, distance: ShootingDistance(25, .yards)!, expectedShots: 2)
        flow.defaults.fireType = .slow
        try shoot(f, flow, shots: [(0, 0), (2, 0)])
        try shoot(f, flow, shots: [(0, 0), (4, 0)])
        flow.defaults.fireType = .rapid
        flow.defaults.timeLimit = 10
        try shoot(f, flow, shots: [(0, 0), (8, 0)])
        flow.defaults.fireType = nil
        flow.defaults.timeLimit = nil
        try shoot(f, flow, shots: [(0, 0), (6, 0)])

        let a = AnalyticsModel(app: f.app)
        a.refresh()
        #expect(a.points.count == 4)
        #expect(a.fireTypes.map(\.label) == ["Slow fire", "Rapid fire"])

        a.filters.fireTypeKey = FireType.slow.storageKey
        a.refresh()
        #expect(a.points.count == 2)
        #expect(abs(a.medianMeanRadius! - 1.5) < 1e-9)
        #expect(a.sampleSummary == "2 groups · 4 shots · 2 excluded")
        #expect(a.exclusionNotes.contains("1 group with no course of fire recorded"))
        #expect(a.exclusionNotes.contains("1 group shot under another course of fire"))

        a.filters.fireTypeKey = FireType.rapid.storageKey
        a.refresh()
        #expect(a.points.count == 1)
        #expect(abs(a.medianExtremeSpread! - 8) < 1e-9)

        // A filter saved for a course of fire no longer present falls back to all.
        a.filters.fireTypeKey = "custom:Gone"
        a.refresh()
        #expect(a.filters.fireTypeKey == nil)
        #expect(a.points.count == 4)
    }

    @Test func timeLimitsReadNaturally() {
        #expect(Format.timeLimit(20) == "20 s")
        #expect(Format.timeLimit(1.5) == "1.5 s")
        #expect(Format.timeLimit(150) == "2 min 30 s")
        #expect(Format.timeLimit(600) == "10 min")
        #expect(Format.timeLimit(nil) == "No time limit")
        #expect(Format.fire(nil, limit: nil) == nil)
        #expect(Format.fire(.slow, limit: nil) == "Slow fire")
        #expect(Format.fire(nil, limit: 10) == "10 s limit")
        #expect(Format.fire(.custom("Stage 2"), limit: 4) == "Stage 2 · 4 s")
    }

    @Test func savedAnalyticsFiltersFromBeforeFireTagsStillLoad() throws {
        let old = Data(#"{"distanceKey":22860}"#.utf8)
        let filters = try JSONDecoder().decode(AnalyticsFilters.self, from: old)
        #expect(filters.distanceKey == 22860)
        #expect(filters.fireTypeKey == nil)
    }
}
