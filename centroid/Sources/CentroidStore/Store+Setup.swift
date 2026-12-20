import CentroidCore
import Foundation

extension CentroidStore {
    public func revision(_ id: SetupRevisionID) throws -> SetupRevision? {
        guard let row = try db.query("SELECT * FROM setup_revision WHERE id = ?", id.uuid).first else { return nil }
        return try revision(row)
    }

    public func setupHistory(for firearm: FirearmID) throws -> SetupHistory {
        let rows = try db.query("SELECT * FROM setup_revision WHERE firearm_id = ?", firearm.uuid)
        return SetupHistory(firearmID: firearm, revisions: try rows.map(revision))
    }

    public func allSetupHistories() throws -> [SetupHistory] {
        let rows = try db.query("SELECT * FROM setup_revision")
        let revisions = try rows.map(revision)
        return Dictionary(grouping: revisions, by: \.firearmID)
            .map { SetupHistory(firearmID: $0.key, revisions: $0.value) }
            .sorted { $0.firearmID < $1.firearmID }
    }

    /// The setup in effect now, or at `time`.
    public func activeRevision(for firearm: FirearmID, at time: Date? = nil) throws -> SetupRevision? {
        try setupHistory(for: firearm).revision(at: time ?? clock())
    }

    func revision(_ r: Row) throws -> SetupRevision {
        let id = r.string("id")!
        let items = try db.query("SELECT * FROM setup_item WHERE revision_id = ? ORDER BY position", id).map { i in
            SetupItem(
                slot: Slot(rawValue: i.string("slot")!), state: ComponentState(rawValue: i.string("state")!) ?? .unknown,
                accessoryID: i.string("accessory_id").flatMap(AccessoryID.init), label: i.string("label")!,
                settingsNote: i.string("settings_note"), flaggedForComparison: i.bool("flagged")
            )
        }
        return SetupRevision(
            id: SetupRevisionID(id)!, firearmID: FirearmID(r.string("firearm_id")!)!,
            parentID: r.string("parent_id").flatMap(SetupRevisionID.init), firearmLabel: r.string("firearm_label")!,
            name: r.string("name")!, changeNote: r.string("change_note"), effectiveAt: r.date("effective_at")!,
            createdAt: r.date("created_at")!, items: items, photoMediaID: r.string("photo_media_id").flatMap(MediaID.init)
        )
    }

    func insert(_ revision: SetupRevision) throws {
        try db.run(
            "INSERT INTO setup_revision (id, firearm_id, parent_id, firearm_label, name, change_note, effective_at, created_at, combination_key, photo_media_id) VALUES (?,?,?,?,?,?,?,?,?,?)",
            revision.id.uuid, revision.firearmID.uuid, revision.parentID?.uuid, revision.firearmLabel, revision.name,
            revision.changeNote, revision.effectiveAt, revision.createdAt, revision.combinationKey, revision.photoMediaID?.uuid
        )
        for (position, item) in revision.items.enumerated() {
            try db.run(
                "INSERT INTO setup_item (revision_id, position, slot, state, accessory_id, label, settings_note, flagged) VALUES (?,?,?,?,?,?,?,?)",
                revision.id.uuid, position, item.slot.rawValue, item.state.rawValue, item.accessoryID?.uuid, item.label,
                item.settingsNote, item.flaggedForComparison
            )
        }
    }

    /// Works out a setup change without saving anything, so the interface can preview
    /// the revisions, affected groups and any accessory that would move.
    public func planSetupChange(_ request: SetupChangeRequest) throws -> SetupChangePlan {
        let groups = try groups(firearm: request.firearm.id)
        do {
            return try SetupPlanner.plan(request, histories: try allSetupHistories(), groups: groups, now: clock())
        } catch let error as SetupPlanningError {
            throw StoreError.planning(error)
        }
    }

    /// Saves a plan in one transaction. Re-pinned groups are recorded in the audit log
    /// under one batch so the change can be undone. Returns that batch, if any group moved.
    @discardableResult
    public func apply(_ plan: SetupChangePlan) throws -> AuditBatchID? {
        try db.transaction {
            for revision in plan.revisions + plan.closures { try insert(revision) }
            guard !plan.repins.isEmpty else { return nil }
            let batch = AuditBatchID()
            for repin in plan.repins {
                guard let group = try group(repin.groupID), group.setup == repin.before else {
                    throw StoreError.stalePlan(repin.groupID)
                }
                try setGroupSetup(repin.groupID, to: repin.after, batch: batch, kind: "setup-change")
            }
            return batch
        }
    }

    /// Plans and saves a change in one step. Throws `.planning(.installationConflict)`
    /// when an accessory would have to leave another firearm; ask, then retry with
    /// `confirmCloseConflicts`.
    @discardableResult
    public func changeSetup(_ request: SetupChangeRequest) throws -> SetupChangePlan {
        let plan = try planSetupChange(request)
        try apply(plan)
        return plan
    }
}
