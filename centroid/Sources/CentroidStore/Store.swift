import CentroidCore
import CentroidMeasure
import Foundation

public enum StoreError: Error, Equatable, Sendable {
    case newerDatabase(found: Int, supported: Int)
    case sealingFailed
    case unsupportedBackup(String)
    case wrongPassphrase
    case notFound(String)
    case invalid(String)
    /// Another accepted result was saved since this candidate was started. Both are
    /// kept; the user chooses which to accept.
    case analysisConflict(current: AnalysisID?, candidate: AnalysisID)
    /// A record changed after the batch being undone. Nothing was undone.
    case undoConflict(entity: String)
    /// A plan no longer matches the data it was made from. Plan again.
    case stalePlan(GroupID)
    case planning(SetupPlanningError)
}

/// The on-device journal: one SQLite file plus original media, all usable offline.
///
/// Every public write runs in a single transaction. The type is not thread-safe; the
/// app owns one instance behind an actor.
public final class CentroidStore {
    public let directory: URL
    let db: Database
    let media: MediaStore
    let sealer: FieldSealer
    let clock: () -> Date
    /// Recorded on audit events.
    public var actor = "user"

    /// Opens or creates a store in `directory`, migrating it to the current schema.
    public init(directory: URL, keys: KeyProvider, clock: @escaping () -> Date = Date.init) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        db = try Database(path: directory.appendingPathComponent("centroid.sqlite").path)
        media = try MediaStore(directory: directory.appendingPathComponent("media", isDirectory: true))
        sealer = FieldSealer(key: try keys.fieldKey())
        self.clock = clock
        try Schema.migrate(db)
    }

    public var schemaVersion: Int { (try? db.userVersion) ?? 0 }

    // MARK: Audit

    func audit(_ batch: AuditBatchID, kind: String, entity: String, id: String, field: String, before: String?, after: String?, undoes: AuditBatchID? = nil) throws {
        try db.run(
            "INSERT INTO audit_event (id, batch_id, kind, entity_type, entity_id, field, before_json, after_json, actor, at, undoes) VALUES (?,?,?,?,?,?,?,?,?,?,?)",
            AuditEventID().uuid, batch.uuid, kind, entity, id, field, before, after, actor, clock(), undoes?.uuid
        )
    }

    public func auditEvents(batch: AuditBatchID) throws -> [AuditEvent] {
        try db.query("SELECT * FROM audit_event WHERE batch_id = ? ORDER BY at, rowid", batch.uuid).map(auditEvent)
    }

    public func auditEvents(entityID: String) throws -> [AuditEvent] {
        try db.query("SELECT * FROM audit_event WHERE entity_id = ? ORDER BY at, rowid", entityID).map(auditEvent)
    }

    func auditEvent(_ r: Row) -> AuditEvent {
        AuditEvent(
            id: AuditEventID(r.string("id")!)!, batchID: AuditBatchID(r.string("batch_id")!)!, kind: r.string("kind")!,
            entityType: r.string("entity_type")!, entityID: r.string("entity_id")!, field: r.string("field")!,
            before: r.string("before_json"), after: r.string("after_json"), actor: r.string("actor")!,
            at: r.date("at")!, undoes: r.string("undoes").flatMap(AuditBatchID.init)
        )
    }
}

// MARK: - Collection

extension CentroidStore {
    @discardableResult
    public func addFirearm(_ f: Firearm) throws -> Firearm {
        try validateName(f.displayName)
        try db.transaction {
            try db.run(
                """
                INSERT INTO firearm (id, display_name, manufacturer, model, variant, chambering, year, year_estimated,
                    barrel_length_value, barrel_length_unit, ownership, status, notes, cover_media_id, created_at, archived_at)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                """,
                f.id.uuid, f.displayName, f.manufacturer, f.model, f.variant, f.chambering, f.year, f.yearIsEstimated,
                f.barrelLength?.value, f.barrelLength?.unit.rawValue, f.ownership.rawValue, f.status.rawValue,
                f.notes, f.coverMediaID?.uuid, f.createdAt, f.archivedAt
            )
        }
        return f
    }

    /// Updates the gallery record. Setup revisions and groups keep the labels they were
    /// saved with, so old scorecards do not change.
    public func updateFirearm(_ f: Firearm) throws {
        try validateName(f.displayName)
        let changed = try db.transaction {
            try db.run(
                """
                UPDATE firearm SET display_name = ?, manufacturer = ?, model = ?, variant = ?, chambering = ?, year = ?,
                    year_estimated = ?, barrel_length_value = ?, barrel_length_unit = ?, ownership = ?, status = ?, notes = ?,
                    cover_media_id = ?, archived_at = ?
                WHERE id = ?
                """,
                f.displayName, f.manufacturer, f.model, f.variant, f.chambering, f.year, f.yearIsEstimated,
                f.barrelLength?.value, f.barrelLength?.unit.rawValue, f.ownership.rawValue, f.status.rawValue, f.notes,
                f.coverMediaID?.uuid, f.archivedAt, f.id.uuid
            )
        }
        if changed == 0 { throw StoreError.notFound("firearm \(f.id)") }
    }

    /// Takes the firearm out of the active collection. Every historical record stays.
    public func archiveFirearm(_ id: FirearmID, status: ItemStatus = .retired) throws {
        guard var f = try firearm(id) else { throw StoreError.notFound("firearm \(id)") }
        f.archivedAt = clock()
        f.status = status
        try updateFirearm(f)
    }

    public func firearm(_ id: FirearmID) throws -> Firearm? {
        try db.query("SELECT * FROM firearm WHERE id = ?", id.uuid).first.map(firearm)
    }

    public func firearms(includeArchived: Bool = false) throws -> [Firearm] {
        try db.query("SELECT * FROM firearm \(includeArchived ? "" : "WHERE archived_at IS NULL") ORDER BY display_name COLLATE NOCASE")
            .map(firearm)
    }

    func firearm(_ r: Row) -> Firearm {
        Firearm(
            id: FirearmID(r.string("id")!)!, displayName: r.string("display_name")!, manufacturer: r.string("manufacturer"),
            model: r.string("model"), variant: r.string("variant"), chambering: r.string("chambering"), year: r.int("year"),
            yearIsEstimated: r.bool("year_estimated"),
            barrelLength: r.double("barrel_length_value").flatMap { v in
                r.string("barrel_length_unit").flatMap(EnteredLength.Unit.init).map { EnteredLength(value: v, unit: $0) }
            },
            ownership: Ownership(rawValue: r.string("ownership")!) ?? .owned,
            status: ItemStatus(rawValue: r.string("status")!) ?? .active, notes: r.string("notes"),
            coverMediaID: r.string("cover_media_id").flatMap(MediaID.init), createdAt: r.date("created_at")!,
            archivedAt: r.date("archived_at")
        )
    }

    @discardableResult
    public func addAccessory(_ a: Accessory) throws -> Accessory {
        try validateName(a.label)
        try db.transaction {
            try db.run(
                "INSERT INTO accessory (id, category, manufacturer, model, label, status, notes, created_at, archived_at) VALUES (?,?,?,?,?,?,?,?,?)",
                a.id.uuid, a.category, a.manufacturer, a.model, a.label, a.status.rawValue, a.notes, a.createdAt, a.archivedAt
            )
        }
        return a
    }

    public func updateAccessory(_ a: Accessory) throws {
        try validateName(a.label)
        let changed = try db.transaction {
            try db.run(
                "UPDATE accessory SET category = ?, manufacturer = ?, model = ?, label = ?, status = ?, notes = ?, archived_at = ? WHERE id = ?",
                a.category, a.manufacturer, a.model, a.label, a.status.rawValue, a.notes, a.archivedAt, a.id.uuid
            )
        }
        if changed == 0 { throw StoreError.notFound("accessory \(a.id)") }
    }

    public func accessory(_ id: AccessoryID) throws -> Accessory? {
        try db.query("SELECT * FROM accessory WHERE id = ?", id.uuid).first.map(accessory)
    }

    public func accessories(includeArchived: Bool = false) throws -> [Accessory] {
        try db.query("SELECT * FROM accessory \(includeArchived ? "" : "WHERE archived_at IS NULL") ORDER BY label COLLATE NOCASE")
            .map(accessory)
    }

    func accessory(_ r: Row) -> Accessory {
        Accessory(
            id: AccessoryID(r.string("id")!)!, category: r.string("category")!, manufacturer: r.string("manufacturer"),
            model: r.string("model"), label: r.string("label")!, status: ItemStatus(rawValue: r.string("status")!) ?? .active,
            notes: r.string("notes"), createdAt: r.date("created_at")!, archivedAt: r.date("archived_at")
        )
    }

    // MARK: Private details

    public func setPrivateDetails(_ details: PrivateDetails?, for firearm: FirearmID) throws {
        try setPrivate(details, table: "firearm_private", key: "firearm_id", id: firearm.uuid)
    }

    public func privateDetails(for firearm: FirearmID) throws -> PrivateDetails? {
        try getPrivate(table: "firearm_private", key: "firearm_id", id: firearm.uuid)
    }

    public func setPrivateDetails(_ details: PrivateDetails?, for accessory: AccessoryID) throws {
        try setPrivate(details, table: "accessory_private", key: "accessory_id", id: accessory.uuid)
    }

    public func privateDetails(for accessory: AccessoryID) throws -> PrivateDetails? {
        try getPrivate(table: "accessory_private", key: "accessory_id", id: accessory.uuid)
    }

    func sealContext(table: String, id: String) -> String { "\(table):\(id)" }

    private func setPrivate(_ details: PrivateDetails?, table: String, key: String, id: UUID) throws {
        try db.transaction {
            guard let details else {
                try db.run("DELETE FROM \(table) WHERE \(key) = ?", id)
                return
            }
            let sealed = try sealer.seal(details, context: sealContext(table: table, id: id.uuidString.lowercased()))
            try db.run(
                "INSERT INTO \(table) (\(key), sealed, updated_at) VALUES (?,?,?) ON CONFLICT(\(key)) DO UPDATE SET sealed = excluded.sealed, updated_at = excluded.updated_at",
                id, sealed, clock()
            )
        }
    }

    private func getPrivate(table: String, key: String, id: UUID) throws -> PrivateDetails? {
        guard let row = try db.query("SELECT sealed FROM \(table) WHERE \(key) = ?", id).first, let data = row.data("sealed") else { return nil }
        return try sealer.open(PrivateDetails.self, from: data, context: sealContext(table: table, id: id.uuidString.lowercased()))
    }

    // MARK: Media

    /// Stores a file and returns its media record. The bytes are on disk before this returns.
    func storeMedia(_ data: Data, kind: String, isPrivate: Bool) throws -> (id: MediaID, sha256: String) {
        let sha = Hashing.sha256Hex(data)
        let fileName = try media.write(data)
        let id = MediaID()
        do {
            try db.run(
                "INSERT INTO media (id, sha256, file_name, byte_count, kind, private, created_at) VALUES (?,?,?,?,?,?,?)",
                id.uuid, sha, fileName, data.count, kind, isPrivate, clock()
            )
        } catch {
            media.remove(fileName)
            throw error
        }
        return (id, sha)
    }

    public func mediaData(_ id: MediaID) throws -> Data {
        guard let name = try db.query("SELECT file_name FROM media WHERE id = ?", id.uuid).first?.string("file_name") else {
            throw StoreError.notFound("media \(id)")
        }
        return try media.read(name)
    }

    /// A photo of a firearm or accessory. Earlier cover photos are kept when a new one is chosen.
    @discardableResult
    public func addEquipmentPhoto(_ data: Data, firearm: FirearmID? = nil, accessory: AccessoryID? = nil, revision: SetupRevisionID? = nil, careEvent: CareEventID? = nil, takenAt: Date? = nil, caption: String? = nil, makeCover: Bool = false) throws -> MediaID {
        guard firearm != nil || accessory != nil else { throw StoreError.invalid("A photo needs a firearm or accessory") }
        return try db.transaction {
            let stored = try storeMedia(data, kind: "equipment", isPrivate: false)
            try db.run(
                "INSERT INTO equipment_photo (id, media_id, firearm_id, accessory_id, revision_id, care_event_id, taken_at, caption, created_at) VALUES (?,?,?,?,?,?,?,?,?)",
                UUID(), stored.id.uuid, firearm?.uuid, accessory?.uuid, revision?.uuid, careEvent?.uuid, takenAt, caption, clock()
            )
            if makeCover, let firearm {
                try db.run("UPDATE firearm SET cover_media_id = ? WHERE id = ?", stored.id.uuid, firearm.uuid)
            }
            return stored.id
        }
    }

    public func equipmentPhotos(firearm: FirearmID) throws -> [MediaID] {
        try db.query("SELECT media_id FROM equipment_photo WHERE firearm_id = ? ORDER BY COALESCE(taken_at, created_at)", firearm.uuid)
            .compactMap { $0.string("media_id").flatMap(MediaID.init) }
    }

    /// A receipt or appraisal. Private: never exported, and in backups only when the
    /// user opts into a private backup.
    public func addPrivateAttachment(_ data: Data) throws -> MediaID {
        try db.transaction { try storeMedia(data, kind: "receipt", isPrivate: true).id }
    }

    func validateName(_ name: String) throws {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw StoreError.invalid("A name is required")
        }
    }
}
