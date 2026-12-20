import CentroidCore
import Foundation

extension CentroidStore {
    /// Corrects the equipment recorded for groups the user selected. Nothing else moves.
    /// Every change is logged under one batch, which `undo` reverses.
    @discardableResult
    public func correctSetups(_ changes: [GroupID: SetupReference]) throws -> AuditBatchID {
        let batch = AuditBatchID()
        try db.transaction {
            for (id, after) in changes.sorted(by: { $0.key < $1.key }) {
                try setGroupSetup(id, to: after, batch: batch, kind: "setup-correction")
            }
        }
        return batch
    }

    func setGroupSetup(_ id: GroupID, to after: SetupReference, batch: AuditBatchID, kind: String, undoes: AuditBatchID? = nil) throws {
        guard let g = try group(id) else { throw StoreError.notFound("group \(id)") }
        if g.setup == after { return }
        if let r = after.revisionID {
            guard let revision = try revision(r) else { throw StoreError.notFound("revision \(r)") }
            guard revision.firearmID == g.firearmID else { throw StoreError.invalid("That setup belongs to another firearm") }
        }
        try db.run(
            "UPDATE shot_group SET setup_state = ?, setup_revision_id = ? WHERE id = ?",
            setupState(after), after.revisionID?.uuid, id.uuid
        )
        try db.run("UPDATE usage_entry SET setup_revision_id = ? WHERE group_id = ?", after.revisionID?.uuid, id.uuid)
        try audit(batch, kind: kind, entity: "shot_group", id: id.description, field: "setup",
                  before: try json(g.setup), after: try json(after), undoes: undoes)
    }

    /// Restores every value a batch changed. Refuses, changing nothing, if any of those
    /// values has been changed again since.
    @discardableResult
    public func undo(_ batch: AuditBatchID) throws -> AuditBatchID {
        let events = try auditEvents(batch: batch)
        guard !events.isEmpty else { throw StoreError.notFound("change \(batch)") }
        let reversal = AuditBatchID()
        try db.transaction {
            for event in events.reversed() {
                guard event.entityType == "shot_group", event.field == "setup",
                      let id = GroupID(event.entityID), let before = event.before, let after = event.after else {
                    throw StoreError.invalid("Cannot undo \(event.kind) on \(event.entityType).\(event.field)")
                }
                guard let g = try group(id), try json(g.setup) == after else {
                    throw StoreError.undoConflict(entity: event.entityID)
                }
                try setGroupSetup(id, to: try decode(SetupReference.self, before), batch: reversal, kind: "undo", undoes: batch)
            }
        }
        return reversal
    }
}
