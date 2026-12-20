import CentroidCore
import CentroidMeasure
import Foundation

/// Queries and edits the app's screens need beyond the core journal operations.
extension CentroidStore {
    /// Sessions not yet closed, most recent first.
    public func openSessions() throws -> [Session] {
        try db.query("SELECT * FROM session WHERE ended_at IS NULL ORDER BY started_at DESC").map(session)
    }

    /// Edits a session's own details. Its groups are not touched.
    public func updateSession(_ s: Session) throws {
        let changed = try db.transaction {
            try db.run(
                "UPDATE session SET started_at = ?, ended_at = ?, time_zone = ?, venue = ?, kind = ?, notes = ? WHERE id = ?",
                s.startedAt, s.endedAt, s.timeZoneID, s.venue, s.kind.rawValue, s.notes, s.id.uuid
            )
        }
        if changed == 0 { throw StoreError.notFound("session \(s.id)") }
    }

    /// Every photo taken or imported for a session, linked to a group or not.
    public func captures(session: SessionID) throws -> [Capture] {
        try db.query("SELECT * FROM capture WHERE session_id = ? ORDER BY COALESCE(captured_at, imported_at)", session.uuid).map(capture)
    }

    /// Files a photo under a session, such as an imported photo once it is reviewed.
    public func setCaptureSession(_ id: CaptureID, _ session: SessionID?) throws {
        let changed = try db.transaction { try db.run("UPDATE capture SET session_id = ? WHERE id = ?", session?.uuid, id.uuid) }
        if changed == 0 { throw StoreError.notFound("capture \(id)") }
    }

    /// Groups a photo belongs to.
    public func groups(capture: CaptureID) throws -> [ShotGroup] {
        try db.query(
            "SELECT shot_group.* FROM shot_group JOIN group_capture ON group_capture.group_id = shot_group.id WHERE group_capture.capture_id = ? ORDER BY shot_group.started_at, shot_group.created_at, shot_group.rowid",
            capture.uuid
        ).map(group)
    }

    /// Assigns an unassigned group to a firearm, or moves it to another one, at home after
    /// the session. The setup in effect when the group was shot is pinned; its usage entry
    /// follows. Logged so it can be inspected.
    @discardableResult
    public func assignFirearm(_ groupID: GroupID, to firearmID: FirearmID?) throws -> ShotGroup {
        guard var g = try group(groupID) else { throw StoreError.notFound("group \(groupID)") }
        if g.firearmID == firearmID { return g }
        let firearm = try firearmID.flatMap { try self.firearm($0) }
        if firearmID != nil && firearm == nil { throw StoreError.notFound("firearm \(firearmID!)") }
        let setup: SetupReference = try firearmID.flatMap { try activeRevision(for: $0, at: g.startedAt) }.map { .revision($0.id) } ?? .unknown
        let hasUsage = try !db.query("SELECT id FROM usage_entry WHERE group_id = ?", groupID.uuid).isEmpty
        if hasUsage && firearmID == nil { throw StoreError.invalid("Rounds are recorded for this group; assign another firearm instead") }
        try db.transaction {
            let batch = AuditBatchID()
            try db.run(
                "UPDATE shot_group SET firearm_id = ?, firearm_label = ?, setup_state = ?, setup_revision_id = ? WHERE id = ?",
                firearmID?.uuid, firearm?.displayName, setupState(setup), setup.revisionID?.uuid, groupID.uuid
            )
            if let firearmID {
                try db.run("UPDATE usage_entry SET firearm_id = ?, setup_revision_id = ? WHERE group_id = ?", firearmID.uuid, setup.revisionID?.uuid, groupID.uuid)
            }
            try audit(batch, kind: "assign-firearm", entity: "shot_group", id: groupID.description, field: "firearm",
                      before: g.firearmID?.description, after: firearmID?.description)
            try audit(batch, kind: "assign-firearm", entity: "shot_group", id: groupID.description, field: "setup",
                      before: try json(g.setup), after: try json(setup))
        }
        g.firearmID = firearmID
        g.firearmLabel = firearm?.displayName
        g.setup = setup
        return g
    }

    /// Edits details that are not equipment history: ammunition, expected shots, course of
    /// fire and time limit, aim point, bull, notes.
    public func updateGroupDetails(_ g: ShotGroup) throws {
        let changed = try db.transaction {
            try db.run(
                """
                UPDATE shot_group SET ammunition = ?, expected_shots = ?, fire_type = ?, time_limit_s = ?,
                    aim_x = ?, aim_y = ?, bull_id = ?, notes = ? WHERE id = ?
                """,
                g.ammunition, g.expectedShots, g.fireType?.storageKey, g.timeLimit,
                g.aimPoint?.x, g.aimPoint?.y, g.bullID?.uuid, g.notes, g.id.uuid
            )
        }
        if changed == 0 { throw StoreError.notFound("group \(g.id)") }
    }

    public func sheet(_ id: SheetID) throws -> Sheet? {
        try db.query("SELECT * FROM sheet WHERE id = ?", id.uuid).first.map { r in
            Sheet(id: SheetID(r.string("id")!)!, sessionID: SessionID(r.string("session_id")!)!, templateCode: r.string("template_code"),
                  templateVersion: r.int("template_version"), label: r.string("label"), createdAt: r.date("created_at")!)
        }
    }

    public func bulls(sheet: SheetID) throws -> [Bull] {
        try db.query("SELECT * FROM bull WHERE sheet_id = ? ORDER BY position", sheet.uuid).map { r in
            Bull(id: BullID(r.string("id")!)!, sheetID: sheet, index: r.int("position")!, label: r.string("label"))
        }
    }

    /// Care events that touched an accessory, for its own service history.
    public func careEvents(accessory: AccessoryID) throws -> [CareEvent] {
        try db.query(
            "SELECT care_event.* FROM care_event JOIN care_event_item ON care_event_item.care_event_id = care_event.id WHERE care_event_item.accessory_id = ? ORDER BY performed_at",
            accessory.uuid
        ).map(careEvent)
    }
}
