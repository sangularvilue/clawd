import CentroidCore
import Foundation

extension CentroidStore {
    // MARK: Usage

    /// Records how many rounds were fired at a group. A group has one usage entry; calling
    /// this again corrects that entry (with an audit record) instead of adding rounds.
    @discardableResult
    public func setGroupRounds(_ groupID: GroupID, rounds: Int?, quality: CountQuality = .exact) throws -> UsageEntry {
        guard let g = try group(groupID) else { throw StoreError.notFound("group \(groupID)") }
        guard let firearm = g.firearmID else { throw StoreError.invalid("Assign a firearm before recording rounds") }
        let zone = try session(g.sessionID).map { TimeZone(identifier: $0.timeZoneID) ?? .current } ?? .current
        return try db.transaction {
            if let existing = try db.query("SELECT * FROM usage_entry WHERE group_id = ?", groupID.uuid).first.map(usageEntry) {
                let entry = UsageEntry(
                    id: existing.id, firearmID: firearm, sessionID: g.sessionID, groupID: groupID,
                    setupRevisionID: g.setup.revisionID, source: .group, rounds: rounds, quality: quality,
                    time: existing.time, notes: existing.notes, createdAt: existing.createdAt
                )
                try db.run(
                    "UPDATE usage_entry SET rounds = ?, quality = ? WHERE id = ?", entry.rounds, entry.quality.rawValue, entry.id.uuid
                )
                try audit(AuditBatchID(), kind: "edit", entity: "usage_entry", id: entry.id.description, field: "rounds",
                          before: existing.rounds.map(String.init), after: entry.rounds.map(String.init))
                return entry
            }
            let entry = UsageEntry(
                firearmID: firearm, sessionID: g.sessionID, groupID: groupID, setupRevisionID: g.setup.revisionID,
                source: .group, rounds: rounds, quality: quality, time: .exact(g.startedAt, timeZone: zone), createdAt: clock()
            )
            try insert(entry)
            return entry
        }
    }

    /// Adds unscored use, a prior estimate, or any entry not tied to a group.
    @discardableResult
    public func addUsage(_ entry: UsageEntry) throws -> UsageEntry {
        guard entry.source != .group else { throw StoreError.invalid("Use setGroupRounds for a group") }
        try db.transaction { try insert(entry) }
        return entry
    }

    func insert(_ e: UsageEntry) throws {
        try db.run(
            "INSERT INTO usage_entry (id, firearm_id, session_id, group_id, setup_revision_id, source, rounds, quality, time, time_precision, time_zone, notes, created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)",
            e.id.uuid, e.firearmID.uuid, e.sessionID?.uuid, e.groupID?.uuid, e.setupRevisionID?.uuid, e.source.rawValue,
            e.rounds, e.quality.rawValue, e.time.instant, e.time.precision.rawValue, e.time.timeZoneID, e.notes, e.createdAt
        )
    }

    public func usage(firearm: FirearmID) throws -> [UsageEntry] {
        try db.query("SELECT * FROM usage_entry WHERE firearm_id = ? ORDER BY time, created_at", firearm.uuid).map(usageEntry)
    }

    public func usage(session: SessionID) throws -> [UsageEntry] {
        try db.query("SELECT * FROM usage_entry WHERE session_id = ? ORDER BY time, created_at", session.uuid).map(usageEntry)
    }

    public func deleteUsage(_ id: UsageEntryID) throws {
        try db.transaction { _ = try db.run("DELETE FROM usage_entry WHERE id = ?", id.uuid) }
    }

    func usageEntry(_ r: Row) -> UsageEntry {
        UsageEntry(
            id: UsageEntryID(r.string("id")!)!, firearmID: FirearmID(r.string("firearm_id")!)!,
            sessionID: r.string("session_id").flatMap(SessionID.init), groupID: r.string("group_id").flatMap(GroupID.init),
            setupRevisionID: r.string("setup_revision_id").flatMap(SetupRevisionID.init),
            source: UsageSource(rawValue: r.string("source")!) ?? .unscored, rounds: r.int("rounds"),
            quality: CountQuality(rawValue: r.string("quality")!),
            time: RecordedTime(instant: r.date("time")!, precision: TimePrecision(rawValue: r.string("time_precision")!) ?? .exact, timeZoneID: r.string("time_zone")!),
            notes: r.string("notes"), createdAt: r.date("created_at")!
        )
    }

    /// Recorded rounds for a firearm, kept apart from any prior estimate.
    public func recordedRounds(firearm: FirearmID) throws -> RoundCount {
        UsageLedger.recorded(try usage(firearm: firearm), firearm: firearm)
    }

    public func priorEstimate(firearm: FirearmID) throws -> RoundCount? {
        UsageLedger.priorEstimate(try usage(firearm: firearm), firearm: firearm)
    }

    /// Compares the rounds the user says a firearm fired in a session with what is recorded.
    public func reconcile(session: SessionID, firearm: FirearmID, statedTotal: Int) throws -> Reconciliation {
        let entries = try usage(session: session).filter { $0.firearmID == firearm && $0.source != .priorEstimate }
        return UsageLedger.reconcile(sessionTotal: statedTotal, entries: entries)
    }

    /// Records a residual the user confirmed at session close.
    @discardableResult
    public func confirmResidual(session: SessionID, firearm: FirearmID, rounds: Int, at time: Date) throws -> UsageEntry {
        guard let s = try self.session(session) else { throw StoreError.notFound("session \(session)") }
        let setup = try activeRevision(for: firearm, at: time)?.id
        return try addUsage(UsageEntry(
            firearmID: firearm, sessionID: session, setupRevisionID: setup, source: .sessionResidual, rounds: rounds,
            quality: .exact, time: .exact(time, timeZone: TimeZone(identifier: s.timeZoneID) ?? .current), createdAt: clock()
        ))
    }

    // MARK: Care

    @discardableResult
    public func logCare(_ event: CareEvent) throws -> CareEvent {
        try db.transaction {
            try db.run(
                "INSERT INTO care_event (id, firearm_id, kind, scope, performed_at, precision, time_zone, visit_id, notes, provider, created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?)",
                event.id.uuid, event.firearmID?.uuid, event.kind.rawValue, event.scope.rawValue, event.performed.instant,
                event.performed.precision.rawValue, event.performed.timeZoneID, event.visitID, event.notes, event.provider, event.createdAt
            )
            for a in event.accessoryIDs {
                try db.run("INSERT INTO care_event_item (care_event_id, accessory_id) VALUES (?,?)", event.id.uuid, a.uuid)
            }
        }
        return event
    }

    public func careEvents(firearm: FirearmID) throws -> [CareEvent] {
        try db.query("SELECT * FROM care_event WHERE firearm_id = ? ORDER BY performed_at, created_at", firearm.uuid).map(careEvent)
    }

    public func allCareEvents() throws -> [CareEvent] {
        try db.query("SELECT * FROM care_event ORDER BY performed_at, created_at").map(careEvent)
    }

    func careEvent(_ r: Row) throws -> CareEvent {
        let id = r.string("id")!
        let items = try db.query("SELECT accessory_id FROM care_event_item WHERE care_event_id = ?", id)
            .compactMap { $0.string("accessory_id").flatMap(AccessoryID.init) }
        return CareEvent(
            id: CareEventID(id)!, firearmID: r.string("firearm_id").flatMap(FirearmID.init), accessoryIDs: items,
            kind: CareKind(rawValue: r.string("kind")!) ?? .other, scope: CareScope(rawValue: r.string("scope")!) ?? .partial,
            performed: RecordedTime(instant: r.date("performed_at")!, precision: TimePrecision(rawValue: r.string("precision")!) ?? .exact, timeZoneID: r.string("time_zone")!),
            visitID: r.string("visit_id").flatMap(UUID.init(uuidString:)), notes: r.string("notes"),
            provider: r.string("provider"), createdAt: r.date("created_at")!
        )
    }

    /// Records whether same-day use came before or after a care event.
    public func answerCareOrder(_ answer: CareOrderAnswer) throws {
        guard answer.usageCame != .unclear else { throw StoreError.invalid("Answer before or after") }
        try db.transaction {
            try db.run(
                "INSERT INTO care_order (usage_entry_id, care_event_id, usage_came) VALUES (?,?,?) ON CONFLICT DO UPDATE SET usage_came = excluded.usage_came",
                answer.usageEntryID.uuid, answer.careEventID.uuid, answer.usageCame.rawValue
            )
        }
    }

    public func sinceCleaning(firearm: FirearmID) throws -> SinceCleaning {
        let answers = try db.query("SELECT * FROM care_order").map { r in
            CareOrderAnswer(
                usageEntryID: UsageEntryID(r.string("usage_entry_id")!)!, careEventID: CareEventID(r.string("care_event_id")!)!,
                usageCame: TemporalOrder(rawValue: r.string("usage_came")!) ?? .unclear
            )
        }
        return CareLedger.sinceCleaning(of: firearm, usage: try usage(firearm: firearm), care: try careEvents(firearm: firearm), answers: answers)
    }

    // MARK: Reminders

    @discardableResult
    public func addReminder(_ r: Reminder) throws -> Reminder {
        try db.transaction {
            try db.run(
                "INSERT INTO reminder (id, firearm_id, accessory_id, title, basis, state, completed_by, created_at) VALUES (?,?,?,?,?,?,?,?)",
                r.id.uuid, r.firearmID?.uuid, r.accessoryID?.uuid, r.title, try json(r.basis), try json(r.state), nil as String?, r.createdAt
            )
        }
        return r
    }

    public func reminders() throws -> [Reminder] {
        try db.query("SELECT * FROM reminder ORDER BY created_at").map { r in
            Reminder(
                id: ReminderID(r.string("id")!)!, firearmID: r.string("firearm_id").flatMap(FirearmID.init),
                accessoryID: r.string("accessory_id").flatMap(AccessoryID.init), title: r.string("title")!,
                basis: try decode(ReminderBasis.self, r.string("basis")!), state: try decode(ReminderState.self, r.string("state")!),
                createdAt: r.date("created_at")!
            )
        }
    }

    /// Reminders due now, evaluated in the app. Works with notifications denied.
    public func dueReminders(now: Date? = nil) throws -> [Reminder] {
        let at = now ?? clock()
        var cache: [FirearmID: SinceCleaning] = [:]
        return try reminders().filter { r in
            var since: SinceCleaning?
            if let f = r.firearmID {
                if cache[f] == nil { cache[f] = try sinceCleaning(firearm: f) }
                since = cache[f]
            }
            return r.isDue(now: at, sinceCleaning: since)
        }
    }

    /// Seen; no further alerts. Not a record of work.
    public func acknowledgeReminder(_ id: ReminderID) throws {
        try setReminderState(id, .acknowledged(at: clock()), completedBy: nil)
    }

    public func snoozeReminder(_ id: ReminderID, until: Date) throws {
        try setReminderState(id, .snoozed(until: until), completedBy: nil)
    }

    /// Closes a reminder against care already logged. Completing never logs care by itself.
    public func completeReminder(_ id: ReminderID, with careEvent: CareEventID) throws {
        try setReminderState(id, .completed(by: careEvent, at: clock()), completedBy: careEvent)
    }

    private func setReminderState(_ id: ReminderID, _ state: ReminderState, completedBy: CareEventID?) throws {
        let changed = try db.transaction {
            try db.run("UPDATE reminder SET state = ?, completed_by = ? WHERE id = ?", try json(state), completedBy?.uuid, id.uuid)
        }
        if changed == 0 { throw StoreError.notFound("reminder \(id)") }
    }

    // MARK: Expenses

    @discardableResult
    public func addExpense(_ e: Expense) throws -> Expense {
        try db.transaction {
            try db.run(
                "INSERT INTO expense (id, amount_minor, currency, category, incurred_at, notes, created_at) VALUES (?,?,?,?,?,?,?)",
                e.id.uuid, e.amount.minorUnits, e.amount.currency, e.category, e.incurredAt, e.notes, e.createdAt
            )
            for link in e.links {
                try db.run("INSERT INTO expense_link (expense_id, entity_type, entity_id) VALUES (?,?,?)", e.id.uuid, link.entityType, link.entityID)
            }
        }
        return e
    }

    public func expenses() throws -> [Expense] {
        try db.query("SELECT * FROM expense ORDER BY COALESCE(incurred_at, created_at)").map { r in
            let id = r.string("id")!
            let links = try db.query("SELECT entity_type, entity_id FROM expense_link WHERE expense_id = ?", id)
                .map { RecordLink(entityType: $0.string("entity_type")!, entityID: $0.string("entity_id")!) }
            return Expense(
                id: ExpenseID(id)!, amount: Money(minorUnits: r.int("amount_minor")!, currency: r.string("currency")!),
                category: r.string("category")!, incurredAt: r.date("incurred_at"), notes: r.string("notes"),
                links: Set(links), createdAt: r.date("created_at")!
            )
        }
    }

    // MARK: JSON columns

    func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try JSONEncoder.canonical.encode(value), as: UTF8.self)
    }

    func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try JSONDecoder.canonical.decode(type, from: Data(text.utf8))
    }
}
