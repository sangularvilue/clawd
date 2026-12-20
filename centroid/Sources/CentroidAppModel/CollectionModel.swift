import Foundation
import Observation

public struct FirearmCard: Identifiable, Hashable, Sendable {
    public let firearm: Firearm
    public let subtitle: String
    public let setupName: String?
    public let recorded: String
    public let sinceCleaning: String
    public var id: FirearmID { firearm.id }
}

public struct AccessoryRow: Identifiable, Hashable, Sendable {
    public let accessory: Accessory
    /// Where it is fitted now, if anywhere.
    public let fittedTo: String?
    public var id: AccessoryID { accessory.id }
}

/// The collection gallery.
@MainActor
@Observable
public final class CollectionModel {
    public let app: AppModel
    public var showArchived = false
    public private(set) var cards: [FirearmCard] = []
    public private(set) var accessories: [AccessoryRow] = []

    public init(app: AppModel) {
        self.app = app
    }

    public func refresh() {
        let list = showArchived ? app.firearms + app.archivedFirearms : app.firearms
        cards = list.compactMap { f in
            app.read { store in
                let since = try store.sinceCleaning(firearm: f.id)
                return FirearmCard(
                    firearm: f,
                    subtitle: [f.manufacturer, f.model, f.chambering].compactMap { $0 }.joined(separator: " · "),
                    setupName: try store.activeRevision(for: f.id, at: app.now)?.name,
                    recorded: try store.recordedRounds(firearm: f.id).recordedDescription,
                    sinceCleaning: since.description
                )
            }
        }
        let histories = app.read { try $0.allSetupHistories() } ?? []
        accessories = app.accessories.filter { showArchived || $0.archivedAt == nil }.map { a in
            let open = Installations.intervals(for: a.id, in: histories).last { $0.end == nil }
            return AccessoryRow(accessory: a, fittedTo: open.flatMap { app.firearm($0.firearmID)?.displayName })
        }
    }

    /// Adds a firearm. Only a display name is required.
    @discardableResult
    public func addFirearm(_ draft: Firearm, setup: [SetupItem]? = nil) -> Firearm? {
        guard let f = app.perform({ try $0.addFirearm(draft) }) else { return nil }
        if let setup {
            app.perform { try $0.changeSetup(SetupChangeRequest(firearm: f, items: setup, name: "Factory", effectiveAt: app.now)) }
        }
        return f
    }

    @discardableResult
    public func addAccessory(_ draft: Accessory) -> Accessory? {
        app.perform { try $0.addAccessory(draft) }
    }
}

/// An entry in a firearm's service timeline.
public struct TimelineItem: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case setup, care, usage, photo, group }
    public let id: String
    public let kind: Kind
    public let date: Date
    public let title: String
    public let detail: String?
    public let symbol: String
}

/// A firearm's detail screen: counters that open their records, setup, history, care,
/// photos and masked private details.
@MainActor
@Observable
public final class FirearmDetailModel {
    public let app: AppModel
    public private(set) var firearm: Firearm
    public private(set) var currentSetup: SetupRevision?
    public private(set) var revisions: [SetupRevision] = []
    public private(set) var recorded = RoundCount()
    public private(set) var priorEstimate: RoundCount?
    public private(set) var since: SinceCleaning?
    /// The usage entries behind "since cleaning", so the counter can be inspected.
    public private(set) var countedUsage: [UsageEntry] = []
    public private(set) var usage: [UsageEntry] = []
    public private(set) var care: [CareEvent] = []
    public private(set) var photos: [MediaID] = []
    public private(set) var reminders: [Reminder] = []
    public private(set) var timeline: [TimelineItem] = []
    /// Shown only after authentication, and cleared when the screen goes away.
    public private(set) var revealedPrivate: PrivateDetails?
    public private(set) var hasPrivateDetails = false

    public init(app: AppModel, firearm: Firearm) {
        self.app = app
        self.firearm = firearm
    }

    public func refresh() {
        guard let f = app.read({ try $0.firearm(firearm.id) }) ?? nil else { return }
        firearm = f
        app.read { store in
            let history = try store.setupHistory(for: f.id)
            revisions = history.revisions
            currentSetup = history.revision(at: app.now)
            usage = try store.usage(firearm: f.id)
            recorded = UsageLedger.recorded(usage, firearm: f.id)
            priorEstimate = UsageLedger.priorEstimate(usage, firearm: f.id)
            let s = try store.sinceCleaning(firearm: f.id)
            since = s
            countedUsage = usage.filter { s.counted.contains($0.id) }
            care = try store.careEvents(firearm: f.id)
            photos = try store.equipmentPhotos(firearm: f.id)
            reminders = try store.reminders().filter { $0.firearmID == f.id }
            hasPrivateDetails = try store.privateDetails(for: f.id) != nil
            timeline = try buildTimeline(store: store, history: history)
        }
    }

    private func buildTimeline(store: CentroidStore, history: SetupHistory) throws -> [TimelineItem] {
        var items: [TimelineItem] = []
        var previous: SetupRevision?
        for r in history.revisions {
            items.append(TimelineItem(id: "setup-\(r.id)", kind: .setup, date: r.effectiveAt, title: r.name,
                                      detail: SetupDifference(from: previous, to: r).summary, symbol: "wrench.and.screwdriver"))
            previous = r
        }
        for c in care {
            let k = Format.careKind(c.kind)
            let scope = c.scope == .firearm ? nil : (c.scope == .partial ? "Partial" : "Accessories only")
            items.append(TimelineItem(id: "care-\(c.id)", kind: .care, date: c.performed.instant, title: k.title,
                                      detail: [scope, c.notes].compactMap { $0 }.joined(separator: " · ").nilIfBlank, symbol: k.symbol))
        }
        for u in usage where u.source != .group {
            let what: String
            switch u.source {
            case .unscored: what = "Unscored rounds"
            case .sessionResidual: what = "Session remainder"
            case .priorEstimate: what = "Prior use (estimate)"
            case .group: what = "Group"
            }
            items.append(TimelineItem(id: "usage-\(u.id)", kind: .usage, date: u.time.instant, title: what,
                                      detail: u.rounds.map { "\($0) rounds\(u.quality == .estimated ? " (estimated)" : "")" } ?? "Count unknown",
                                      symbol: "number"))
        }
        for g in try store.groups(firearm: firearm.id) {
            let rounds = usage.first { $0.groupID == g.id }?.rounds
            items.append(TimelineItem(id: "group-\(g.id)", kind: .group, date: g.startedAt, title: "Group",
                                      detail: [Format.distance(g.distance), rounds.map { "\($0) rounds" }].compactMap { $0 }.joined(separator: " · "),
                                      symbol: "target"))
        }
        return items.sorted { $0.date > $1.date }
    }

    public var lastCleaningText: String { since.map { Format.lastCleaning($0) } ?? "No cleaning recorded" }
    public var sinceCleaningText: String { since?.description ?? "No cleaning recorded" }

    // MARK: Editing

    public func update(_ f: Firearm) {
        if app.perform({ try $0.updateFirearm(f) }) != nil { refresh() }
    }

    public func archive(status: ItemStatus) {
        app.perform { try $0.archiveFirearm(firearm.id, status: status) }
        refresh()
    }

    public func restoreFromArchive() {
        var f = firearm
        f.archivedAt = nil
        f.status = .active
        update(f)
    }

    /// Records one visit with one or more actions. An accessory-only cleaning does not
    /// reset the firearm's cleaning count.
    public func logCare(_ kinds: [CareKind], scope: CareScope, accessories: [AccessoryID] = [], performed: RecordedTime,
                        notes: String? = nil, provider: String? = nil, cost: Money? = nil) {
        guard !kinds.isEmpty else { return }
        let visit = kinds.count > 1 ? UUID() : nil
        app.perform { store in
            var ids: [CareEventID] = []
            for k in kinds {
                let e = try store.logCare(CareEvent(firearmID: firearm.id, accessoryIDs: accessories, kind: k, scope: scope, performed: performed,
                                                    visitID: visit, notes: notes?.nilIfBlank, provider: provider?.nilIfBlank, createdAt: app.now))
                ids.append(e.id)
            }
            if let cost {
                // One expense for the visit, linked to every action, counted once.
                try store.addExpense(Expense(amount: cost, category: "care", incurredAt: performed.instant,
                                             links: Set(ids.map(RecordLink.care) + [.firearm(firearm.id)]), createdAt: app.now))
            }
        }
        refresh()
    }

    /// Records use before records began. Shown apart from recorded rounds.
    public func setPriorEstimate(_ rounds: Int, asOf date: Date) {
        app.perform { try $0.addUsage(UsageEntry(firearmID: firearm.id, source: .priorEstimate, rounds: rounds, quality: .estimated,
                                                time: .day(date), createdAt: app.now)) }
        refresh()
    }

    public func answer(_ entry: UsageEntryID, cameAfterCleaning: Bool) {
        guard let cleaning = since?.lastCleaning else { return }
        app.perform { try $0.answerCareOrder(CareOrderAnswer(usageEntryID: entry, careEventID: cleaning.id, usageCame: cameAfterCleaning ? .after : .before)) }
        refresh()
    }

    public func addPhoto(_ data: Data, caption: String?, makeCover: Bool) {
        app.perform { try $0.addEquipmentPhoto(data, firearm: firearm.id, revision: currentSetup?.id, takenAt: app.now, caption: caption?.nilIfBlank, makeCover: makeCover) }
        refresh()
    }

    public func setCover(_ media: MediaID) {
        var f = firearm
        f.coverMediaID = media
        update(f)
    }

    // MARK: Reminders

    public func addReminder(_ basis: ReminderBasis) {
        app.perform { try $0.addReminder(Reminder(firearmID: firearm.id, basis: basis, createdAt: app.now)) }
        refresh()
    }

    public func acknowledge(_ r: Reminder) { app.perform { try $0.acknowledgeReminder(r.id) }; refresh() }
    public func snooze(_ r: Reminder, days: Int) { app.perform { try $0.snoozeReminder(r.id, until: app.now.addingTimeInterval(Double(days) * 86_400)) }; refresh() }

    /// Completes a reminder by logging the work it asked for.
    public func complete(_ r: Reminder, kind: CareKind = .cleaned) {
        app.perform { store in
            let e = try store.logCare(CareEvent(firearmID: firearm.id, kind: kind, performed: .exact(app.now), createdAt: app.now))
            try store.completeReminder(r.id, with: e.id)
        }
        refresh()
    }

    // MARK: Private details

    /// Call only after the user has authenticated.
    public func revealPrivate() {
        revealedPrivate = app.read { try $0.privateDetails(for: firearm.id) } ?? nil
        if revealedPrivate == nil { revealedPrivate = PrivateDetails() }
    }

    public func hidePrivate() { revealedPrivate = nil }

    public func savePrivate(_ details: PrivateDetails?) {
        let empty = details.map { $0 == PrivateDetails() } ?? true
        app.perform { try $0.setPrivateDetails(empty ? nil : details, for: firearm.id) }
        revealedPrivate = empty ? nil : details
        refresh()
    }
}
