import CentroidMeasure
import Foundation
import Testing
@testable import CentroidCore

let chicago = TimeZone(identifier: "America/Chicago")!

/// 2026-03-14 at the given local time in Chicago.
func at(_ hour: Int, _ minute: Int = 0, day: Int = 14, month: Int = 3) -> Date {
    var c = DateComponents()
    c.year = 2026; c.month = month; c.day = day; c.hour = hour; c.minute = minute
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = chicago
    return cal.date(from: c)!
}

let markI = Firearm(displayName: "Mark I")

func revision(_ firearm: Firearm, _ items: [SetupItem], at time: Date, parent: SetupRevisionID? = nil, name: String = "Setup") -> SetupRevision {
    SetupRevision(firearmID: firearm.id, parentID: parent, firearmLabel: firearm.displayName, name: name, effectiveAt: time, createdAt: time, items: items)
}

func group(_ firearm: Firearm, _ setup: SetupReference, at time: Date) -> ShotGroup {
    ShotGroup(sessionID: SessionID(), firearmID: firearm.id, setup: setup, distance: ShootingDistance(25, .yards), startedAt: time)
}

@Suite("Setup history")
struct SetupHistoryTests {
    let factorySights = SetupItem.factory(.frontSight, "Factory front")
    let factoryRear = SetupItem.factory(.rearSight, "Factory rear")
    let originalGrips = SetupItem.factory(.grip, "Original grips")
    let woodGrips = SetupItem(slot: .grip, state: .aftermarket, label: "Walnut grips")

    @Test("Difference summary names what changed and what did not")
    func summary() {
        let a = revision(markI, [factorySights, factoryRear, originalGrips], at: at(10))
        let b = revision(markI, [factorySights, factoryRear, woodGrips], at: at(10, 30), parent: a.id)
        #expect(SetupDifference(from: a, to: b).summary == "Grip changed · sights unchanged")
    }

    @Test("Returning to an earlier combination shares its key; labels do not split it")
    func combinationKey() {
        let a = revision(markI, [factorySights, originalGrips], at: at(10))
        let renamed = SetupItem.factory(.grip, "Stock grips (renamed)")
        let c = revision(markI, [renamed, factorySights], at: at(10, day: 20))
        #expect(a.combinationKey == c.combinationKey)
        #expect(a.id != c.id)
        let b = revision(markI, [factorySights, woodGrips], at: at(10, 30))
        #expect(a.combinationKey != b.combinationKey)
    }

    @Test("Lookup returns the revision in effect at a time")
    func lookup() {
        let a = revision(markI, [originalGrips], at: at(10))
        let b = revision(markI, [woodGrips], at: at(10, 30))
        let h = SetupHistory(firearmID: markI.id, revisions: [b, a])
        #expect(h.revision(at: at(9))?.id == nil)
        #expect(h.revision(at: at(10, 15))?.id == a.id)
        #expect(h.revision(at: at(10, 30))?.id == b.id)
    }

    @Test("A tracked accessory moving between firearms needs confirmation, then closes the old installation")
    func accessoryMove() throws {
        let other = Firearm(displayName: "Carbine")
        let optic = Accessory(category: "optic", label: "Red dot #2")
        let onCarbine = revision(other, [SetupItem.accessory(.optic, optic)], at: at(9))
        let mark = revision(markI, [factorySights], at: at(9))
        let histories = [SetupHistory(firearmID: other.id, revisions: [onCarbine]), SetupHistory(firearmID: markI.id, revisions: [mark])]
        var request = SetupChangeRequest(firearm: markI, items: [factorySights, .accessory(.optic, optic)], name: "Dot", effectiveAt: at(11))

        #expect(throws: SetupPlanningError.self) { try SetupPlanner.plan(request, histories: histories, groups: [], now: at(11)) }
        do {
            _ = try SetupPlanner.plan(request, histories: histories, groups: [], now: at(11))
        } catch let SetupPlanningError.installationConflict(conflicts) {
            #expect(conflicts.map(\.firearmID) == [other.id])
        }

        request.confirmCloseConflicts = true
        let plan = try SetupPlanner.plan(request, histories: histories, groups: [], now: at(11))
        #expect(plan.closures.count == 1)
        let closure = try #require(plan.closures.first)
        #expect(closure.firearmID == other.id)
        #expect(closure.effectiveAt == at(11))
        #expect(closure.items.first?.state == .absent)

        // The past assignment is preserved in the derived installation history.
        let after = [SetupHistory(firearmID: other.id, revisions: [onCarbine, closure]),
                     SetupHistory(firearmID: markI.id, revisions: [mark] + plan.revisions)]
        let intervals = Installations.intervals(for: optic.id, in: after)
        #expect(intervals.count == 2)
        #expect(intervals[0].firearmID == other.id && intervals[0].end == at(11))
        #expect(intervals[1].firearmID == markI.id && intervals[1].end == nil)
    }

    @Test("Factory components carry no exclusivity")
    func factoryNotExclusive() throws {
        let other = Firearm(displayName: "Twin")
        let histories = [SetupHistory(firearmID: other.id, revisions: [revision(other, [factorySights], at: at(9))])]
        let request = SetupChangeRequest(firearm: markI, items: [factorySights], name: "Initial", effectiveAt: at(10))
        let plan = try SetupPlanner.plan(request, histories: histories, groups: [], now: at(10))
        #expect(plan.closures.isEmpty)
    }

    @Test("This group only: the change is undone straight after the group")
    func thisGroupOnly() throws {
        let a = revision(markI, [factorySights, originalGrips], at: at(10))
        let g = group(markI, .revision(a.id), at: at(10, 15))
        let request = SetupChangeRequest(firearm: markI, items: [factorySights, woodGrips], name: "Walnut", scope: .thisGroupOnly(g.id), effectiveAt: at(10, 20))
        let plan = try SetupPlanner.plan(request, histories: [SetupHistory(firearmID: markI.id, revisions: [a])], groups: [g], now: at(10, 20))
        #expect(plan.revisions.count == 2)
        #expect(plan.repins == [GroupRepin(groupID: g.id, before: .revision(a.id), after: .revision(plan.revisions[0].id))])
        let h = SetupHistory(firearmID: markI.id, revisions: [a] + plan.revisions)
        #expect(h.revision(at: at(10, 20))?.combinationKey == a.combinationKey)
    }

    @Test("Selected previous groups: only the changed slots are applied to each group's own setup")
    func selectedPreviousGroups() throws {
        let rearDot = SetupItem(slot: .rearSight, state: .aftermarket, label: "Fiber rear")
        let a = revision(markI, [factorySights, factoryRear, originalGrips], at: at(10))
        let b = revision(markI, [factorySights, rearDot, originalGrips], at: at(10, 30), parent: a.id)
        let g1 = group(markI, .revision(a.id), at: at(10, 15))
        let g2 = group(markI, .revision(b.id), at: at(10, 45))
        let g3 = group(markI, .revision(b.id), at: at(10, 50))
        let history = SetupHistory(firearmID: markI.id, revisions: [a, b])
        // The user edits the current setup (b) to walnut grips and applies it to g1 and g2.
        let request = SetupChangeRequest(firearm: markI, items: [factorySights, rearDot, woodGrips], name: "Walnut",
                                         scope: .selectedPreviousGroups([g1.id, g2.id]), effectiveAt: at(11))
        let plan = try SetupPlanner.plan(request, histories: [history], groups: [g1, g2, g3], now: at(11))
        let pins = Dictionary(uniqueKeysWithValues: plan.repins.map { ($0.groupID, $0.after.revisionID!) })
        #expect(Set(pins.keys) == [g1.id, g2.id])
        let forG1 = try #require(plan.revisions.first { $0.id == pins[g1.id] })
        let forG2 = try #require(plan.revisions.first { $0.id == pins[g2.id] })
        // g1 keeps the factory rear sight it had at 10:15.
        #expect(forG1.items.contains(factoryRear) && forG1.items.contains(woodGrips))
        #expect(forG2.items.contains(rearDot) && forG2.items.contains(woodGrips))
        // g3 was not selected, so it is only suggested.
        #expect(plan.suggestedGroups == [g3.id])
        // The change also holds from the next group on.
        let merged = SetupHistory(firearmID: markI.id, revisions: history.revisions + plan.revisions)
        #expect(merged.revision(at: at(11, 5))?.items.contains(woodGrips) == true)
    }

    @Test("A backdated change suggests affected groups and re-pins none")
    func backdated() throws {
        let a = revision(markI, [originalGrips], at: at(9))
        let g = group(markI, .revision(a.id), at: at(10, 15))
        let request = SetupChangeRequest(firearm: markI, items: [woodGrips], name: "Walnut", effectiveAt: at(10))
        let plan = try SetupPlanner.plan(request, histories: [SetupHistory(firearmID: markI.id, revisions: [a])], groups: [g], now: at(18))
        #expect(plan.repins.isEmpty)
        #expect(plan.suggestedGroups == [g.id])
    }

    @Test("Imports propose the setup in effect, or leave it unknown")
    func importProposal() {
        let a = revision(markI, [originalGrips], at: at(10))
        let b = revision(markI, [woodGrips], at: at(10, 30))
        let h = SetupHistory(firearmID: markI.id, revisions: [a, b])
        #expect(ImportProposal.setup(captureTimes: [], history: h) == .unknown(.missingTime))
        #expect(ImportProposal.setup(captureTimes: [at(10, 10)], history: h) == .proposed(a.id))
        #expect(ImportProposal.setup(captureTimes: [at(10, 10), at(10, 12)], history: h) == .proposed(a.id))
        #expect(ImportProposal.setup(captureTimes: [at(10, 10), at(10, 40)], history: h) == .unknown(.conflictingTimes))
        #expect(ImportProposal.setup(captureTimes: [at(8)], history: h) == .unknown(.beforeFirstRevision))
    }
}

@Suite("Usage and care")
struct UsageCareTests {
    func entry(_ rounds: Int?, _ quality: CountQuality = .exact, source: UsageSource = .unscored, at time: RecordedTime) -> UsageEntry {
        UsageEntry(firearmID: markI.id, source: source, rounds: rounds, quality: quality, time: time)
    }

    @Test("Unknown usage makes the total a lower bound; prior estimates stay separate")
    func counts() {
        let entries = [
            entry(50, at: .exact(at(10))), entry(30, at: .exact(at(11))), entry(nil, at: .day(at(12))),
            entry(500, .estimated, source: .priorEstimate, at: .day(at(9))),
        ]
        let recorded = UsageLedger.recorded(entries, firearm: markI.id)
        #expect(recorded.total == 80)
        #expect(recorded.recordedDescription == "at least 80 recorded")
        #expect(UsageLedger.priorEstimate(entries, firearm: markI.id)?.estimated == 500)
        #expect(entry(nil, .exact, at: .exact(at(10))).quality == .unknown)
    }

    @Test("Session reconciliation proposes a residual or asks for a correction")
    func reconciliation() {
        let two = [entry(10, source: .group, at: .exact(at(10))), entry(10, source: .group, at: .exact(at(10, 30)))]
        #expect(UsageLedger.reconcile(sessionTotal: 50, entries: two) == .residual(30, hasUnknownEntries: false))
        #expect(UsageLedger.reconcile(sessionTotal: 20, entries: two) == .balanced)
        #expect(UsageLedger.reconcile(sessionTotal: 15, entries: two) == .totalBelowEntries(by: 5))
    }

    @Test("Partial cleaning, accessory cleaning and inspection do not reset the cleaning clock")
    func qualifyingCleaning() {
        let full = CareEvent(firearmID: markI.id, kind: .cleaned, performed: .exact(at(8)))
        let events = [
            full,
            CareEvent(firearmID: markI.id, kind: .cleaned, scope: .partial, performed: .exact(at(12))),
            CareEvent(firearmID: markI.id, accessoryIDs: [AccessoryID()], kind: .cleaned, scope: .accessoriesOnly, performed: .exact(at(13))),
            CareEvent(firearmID: markI.id, kind: .inspected, performed: .exact(at(14))),
        ]
        #expect(CareLedger.lastCleaning(of: markI.id, in: events)?.id == full.id)
    }

    @Test("Same-day use with a date-only cleaning is asked about, then counted as answered")
    func sameDayOrdering() {
        let cleaning = CareEvent(firearmID: markI.id, kind: .cleaned, performed: .day(at(12), timeZone: chicago))
        let before = entry(20, at: .exact(at(9, day: 13), timeZone: chicago))
        let sameDay = entry(40, at: .exact(at(15), timeZone: chicago))
        let after = entry(12, at: .exact(at(9, day: 15), timeZone: chicago))
        var since = CareLedger.sinceCleaning(of: markI.id, usage: [before, sameDay, after], care: [cleaning])
        #expect(since.rounds?.total == 12)
        #expect(since.needsOrdering == [sameDay.id])
        #expect(since.description == "12 recorded since cleaning · 1 to place")

        since = CareLedger.sinceCleaning(of: markI.id, usage: [before, sameDay, after], care: [cleaning],
                                         answers: [CareOrderAnswer(usageEntryID: sameDay.id, careEventID: cleaning.id, usageCame: .after)])
        #expect(since.rounds?.total == 52)
        #expect(since.counted == [sameDay.id, after.id])
        #expect(since.needsOrdering.isEmpty)
    }

    @Test("No cleaning recorded is not zero")
    func noCleaning() {
        let since = CareLedger.sinceCleaning(of: markI.id, usage: [entry(10, at: .exact(at(10)))], care: [])
        #expect(since.rounds == nil)
        #expect(since.description == "No cleaning recorded")
    }

    @Test("Reminders: acknowledge, snooze and complete are separate, and the basis is shown")
    func reminders() {
        let cleaning = CareEvent(firearmID: markI.id, kind: .cleaned, performed: .exact(at(8)))
        let since = CareLedger.sinceCleaning(of: markI.id, usage: [entry(320, at: .exact(at(10)))], care: [cleaning])
        var r = Reminder(firearmID: markI.id, basis: .roundsSinceCleaning(300))
        #expect(r.isDue(now: at(11), sinceCleaning: since))
        #expect(r.basisDescription(sinceCleaning: since) == "After 300 rounds since cleaning (320 recorded since cleaning)")
        r.state = .acknowledged(at: at(11))
        #expect(r.isDue(now: at(11), sinceCleaning: since))
        r.state = .snoozed(until: at(12))
        #expect(!r.isDue(now: at(11), sinceCleaning: since))
        #expect(r.isDue(now: at(13), sinceCleaning: since))
        r.state = .completed(by: cleaning.id, at: at(13))
        #expect(!r.isDue(now: at(14), sinceCleaning: since))
        #expect(r.title == "Maintenance reminder")
    }

    @Test("An expense linked to several records counts once")
    func expenseOnce() {
        let service = CareEventID()
        let e = Expense(amount: Money(minorUnits: 12_500, currency: "USD"), category: "service",
                        links: [.care(service), .firearm(markI.id)])
        #expect(ExpenseLedger.totals([e], linkedTo: [.care(service), .firearm(markI.id)]) == ["USD": 12_500])
    }
}

@Suite("Groups")
struct GroupTests {
    let analysis = AnalysisID()

    @Test("A known shot count that disagrees is preserved for review")
    func discrepancy() {
        let obs = [
            ShotObservation(analysisID: analysis, target: TargetPoint(x: 1, y: 1), review: .confirmed),
            ShotObservation(analysisID: analysis, target: TargetPoint(x: -1, y: 2), review: .confirmed),
            ShotObservation(analysisID: analysis, image: ImagePoint(x: 5, y: 5), review: .confirmed, count: 2),
            ShotObservation(analysisID: analysis, target: TargetPoint(x: 9, y: 9), review: .proposed),
            ShotObservation(analysisID: analysis, target: TargetPoint(x: 9, y: 9), review: .rejected),
        ]
        let e = GroupEvaluation(observations: obs, expectedShots: 5)
        #expect(e.located == 2)
        #expect(e.unlocated == 2)
        #expect(e.pending == 1)
        #expect(e.countDiscrepancy == -1)
        #expect(e.isIncomplete)
        #expect(e.metrics?.count == 2)
        #expect(e.needsCalibration)
    }

    @Test("Distance series exclude unknown and other distances, and count them")
    func distanceFilter() {
        let ten = ShootingDistance(10, .meters)!
        var groups = [ShotGroup]()
        for d in [ShootingDistance(10, .meters), ShootingDistance(10, .yards), nil, ShootingDistance(10, .meters)] {
            groups.append(ShotGroup(sessionID: SessionID(), firearmID: markI.id, setup: .unknown, distance: d, startedAt: at(10)))
        }
        let f = GroupFilter.at(ten, groups)
        #expect(f.included.count == 2)
        #expect(f.excludedOtherDistance == 1)
        #expect(f.excludedUnknownDistance == 1)
    }

    @Test("Unknown and mixed setups stay out of single-setup comparisons")
    func combinationFilter() {
        let r = revision(markI, [.factory(.grip)], at: at(9))
        let d = ShootingDistance(25, .yards)!
        let gs = [group(markI, .revision(r.id), at: at(10)), group(markI, .mixed, at: at(11)), group(markI, .unknown, at: at(12))]
        let f = GroupFilter.combination(r.combinationKey, at: d, gs, revisions: [r.id: r])
        #expect(f.included.map(\.id) == [gs[0].id])
        #expect(f.excludedUnknownOrMixedSetup == 2)
    }
}
