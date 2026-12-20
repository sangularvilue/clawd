import CentroidCore
import Crypto
import Foundation

/// A full, versioned copy of the journal: every table as typed JSON, plus original media.
///
/// A standard backup leaves out private details and private attachments. A private
/// backup includes them and encrypts everything with a key derived from a passphrase;
/// the app asks the user to authenticate before making one. Restoring is idempotent:
/// records already present are skipped, and records that differ are reported as
/// conflicts and left as they are on the device.
struct BackupDocument: Codable {
    var format = "centroid-backup"
    var formatVersion = 1
    var schemaVersion: Int
    var createdAt: Date
    var includesPrivate: Bool
    var tables: [String: [[String: SQLValue]]]
    /// Private details, opened from the device's sealed form. Present only in private backups.
    var privateDetails: [String: [String: PrivateDetails]]?
}

struct BackupHeader: Codable {
    var format = "centroid-backup"
    var formatVersion = 1
    var encrypted: Bool
    var keyDerivation: BackupKeyDerivation?
}

public struct RestoreCounts: Hashable, Sendable {
    public var new = 0
    public var identical = 0
    public var conflicting = 0
}

public struct RestoreConflict: Hashable, Sendable {
    public let table: String
    public let key: String
}

/// What a restore would do, shown to the user before anything changes.
public struct RestorePreview: Sendable {
    public let schemaVersion: Int
    public let includesPrivate: Bool
    public let createdAt: Date
    public var tables: [String: RestoreCounts]
    public var conflicts: [RestoreConflict]
    public var mediaFilesToCopy: Int

    public var newRecords: Int { tables.values.map(\.new).reduce(0, +) }
}

extension CentroidStore {
    /// Writes a backup into an empty or new directory.
    ///
    /// - Parameter passphrase: required for, and only used by, a private backup.
    public func writeBackup(to directory: URL, includePrivate: Bool = false, passphrase: String? = nil) throws {
        if includePrivate, (passphrase ?? "").count < 8 {
            throw StoreError.invalid("A private backup needs a passphrase of at least 8 characters")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: directory.appendingPathComponent("media"), withIntermediateDirectories: true)

        var tables: [String: [[String: SQLValue]]] = [:]
        try db.transaction {
            for table in Schema.tables where !Schema.privateTables.contains(table) {
                let filter = table == "media" && !includePrivate ? " WHERE private = 0" : ""
                tables[table] = try db.query("SELECT * FROM \(table)\(filter) ORDER BY rowid").map { row in
                    Dictionary(uniqueKeysWithValues: zip(row.columns, row.values))
                }
            }
        }
        var privateDetails: [String: [String: PrivateDetails]]?
        if includePrivate {
            var firearms: [String: PrivateDetails] = [:]
            for row in try db.query("SELECT firearm_id FROM firearm_private") {
                let id = FirearmID(row.string("firearm_id")!)!
                firearms[id.description] = try self.privateDetails(for: id)
            }
            var accessories: [String: PrivateDetails] = [:]
            for row in try db.query("SELECT accessory_id FROM accessory_private") {
                let id = AccessoryID(row.string("accessory_id")!)!
                accessories[id.description] = try self.privateDetails(for: id)
            }
            privateDetails = ["firearm": firearms, "accessory": accessories]
        }

        let document = BackupDocument(
            schemaVersion: try db.userVersion, createdAt: clock(), includesPrivate: includePrivate,
            tables: tables, privateDetails: privateDetails
        )
        let json = try JSONEncoder.canonical.encode(document)

        var header = BackupHeader(encrypted: includePrivate)
        var key: SymmetricKey?
        if includePrivate, let passphrase {
            let kdf = BackupKeyDerivation.fresh()
            header.keyDerivation = kdf
            key = try kdf.key(passphrase: passphrase)
        }
        func write(_ data: Data, _ name: String) throws {
            let out = try key.map { try sealData(data, key: $0) } ?? data
            try out.write(to: directory.appendingPathComponent(name), options: .atomic)
        }
        try JSONEncoder.canonical.encode(header).write(to: directory.appendingPathComponent("header.json"), options: .atomic)
        try write(json, "backup.json")
        for row in tables["media"] ?? [] {
            guard case .text(let name)? = row["file_name"] else { continue }
            try write(try media.read(name), "media/" + name)
        }
    }

    /// Reads a backup and reports what restoring it would do, without changing anything.
    public func previewRestore(from directory: URL, passphrase: String? = nil) throws -> RestorePreview {
        let (document, _) = try readBackup(directory, passphrase: passphrase)
        return try plan(document, apply: false, from: directory, key: nil)
    }

    /// Restores a backup in one transaction and returns what was done.
    @discardableResult
    public func restore(from directory: URL, passphrase: String? = nil) throws -> RestorePreview {
        let (document, key) = try readBackup(directory, passphrase: passphrase)
        return try plan(document, apply: true, from: directory, key: key)
    }

    private func readBackup(_ directory: URL, passphrase: String?) throws -> (BackupDocument, SymmetricKey?) {
        let header = try JSONDecoder.canonical.decode(BackupHeader.self, from: Data(contentsOf: directory.appendingPathComponent("header.json")))
        guard header.format == "centroid-backup", header.formatVersion == 1 else {
            throw StoreError.unsupportedBackup("\(header.format) v\(header.formatVersion)")
        }
        var key: SymmetricKey?
        var data = try Data(contentsOf: directory.appendingPathComponent("backup.json"))
        if header.encrypted {
            guard let passphrase, let kdf = header.keyDerivation else { throw StoreError.wrongPassphrase }
            key = try kdf.key(passphrase: passphrase)
            do { data = try openData(data, key: key!) } catch { throw StoreError.wrongPassphrase }
        }
        let document = try JSONDecoder.canonical.decode(BackupDocument.self, from: data)
        guard document.schemaVersion <= (try db.userVersion) else {
            throw StoreError.newerDatabase(found: document.schemaVersion, supported: try db.userVersion)
        }
        return (document, key)
    }

    private func primaryKey(_ table: String) throws -> [String] {
        try db.query("PRAGMA table_info(\(table))")
            .filter { ($0.int("pk") ?? 0) > 0 }
            .sorted { ($0.int("pk") ?? 0) < ($1.int("pk") ?? 0) }
            .map { $0.string("name")! }
    }

    private func plan(_ document: BackupDocument, apply: Bool, from directory: URL, key: SymmetricKey?) throws -> RestorePreview {
        var preview = RestorePreview(
            schemaVersion: document.schemaVersion, includesPrivate: document.includesPrivate,
            createdAt: document.createdAt, tables: [:], conflicts: [], mediaFilesToCopy: 0
        )
        var filesToCopy: [String] = []
        let body = {
            if apply { try self.db.execute("PRAGMA defer_foreign_keys = ON") }
            for table in Schema.tables where !Schema.privateTables.contains(table) {
                let pk = try self.primaryKey(table)
                var counts = RestoreCounts()
                for row in document.tables[table] ?? [] {
                    let keyValues = pk.map { row[$0] ?? .null }
                    let existing = try self.db.query(
                        "SELECT * FROM \(table) WHERE " + pk.map { "\($0) = ?" }.joined(separator: " AND "), keyValues
                    ).first
                    if let existing {
                        let same = existing.columns.allSatisfy { column in row[column].map { $0 == existing[column] } ?? true }
                        if same { counts.identical += 1 } else {
                            counts.conflicting += 1
                            preview.conflicts.append(RestoreConflict(table: table, key: keyValues.map(Self.describe).joined(separator: "/")))
                        }
                        continue
                    }
                    counts.new += 1
                    if table == "media", case .text(let name)? = row["file_name"] { filesToCopy.append(name) }
                    if apply {
                        let columns = row.keys.sorted()
                        try self.db.run(
                            "INSERT INTO \(table) (\(columns.joined(separator: ", "))) VALUES (\(columns.map { _ in "?" }.joined(separator: ",")))",
                            columns.map { row[$0]! }
                        )
                    }
                }
                preview.tables[table] = counts
            }
            for (kind, records) in document.privateDetails ?? [:] {
                var counts = RestoreCounts()
                for (idText, details) in records.sorted(by: { $0.key < $1.key }) {
                    let current: PrivateDetails?
                    switch kind {
                    case "firearm": current = try FirearmID(idText).flatMap { try self.privateDetails(for: $0) }
                    case "accessory": current = try AccessoryID(idText).flatMap { try self.privateDetails(for: $0) }
                    default: continue
                    }
                    if let current {
                        if current == details { counts.identical += 1 } else {
                            counts.conflicting += 1
                            preview.conflicts.append(RestoreConflict(table: "\(kind)_private", key: idText))
                        }
                        continue
                    }
                    counts.new += 1
                    if apply {
                        if kind == "firearm", let id = FirearmID(idText) { try self.setPrivateDetails(details, for: id) }
                        if kind == "accessory", let id = AccessoryID(idText) { try self.setPrivateDetails(details, for: id) }
                    }
                }
                preview.tables["\(kind)_private"] = counts
            }
            preview.mediaFilesToCopy = filesToCopy.count
        }
        if apply {
            var copied: [String] = []
            do {
                // Files first, so a committed row never points at a missing file.
                for name in filesToCopyFor(document: document) where !FileManager.default.fileExists(atPath: media.url(for: name).path) {
                    var data = try Data(contentsOf: directory.appendingPathComponent("media/" + name))
                    if let key { data = try openData(data, key: key) }
                    try data.write(to: media.url(for: name), options: .atomic)
                    copied.append(name)
                }
                try db.transaction { try body() }
                if !(try db.foreignKeyViolations()).isEmpty { throw StoreError.invalid("Backup references missing records") }
                // Remove files whose rows turned out to be conflicts rather than new.
                for name in copied where !filesToCopy.contains(name) { media.remove(name) }
            } catch {
                for name in copied { media.remove(name) }
                throw error
            }
        } else {
            try body()
        }
        return preview
    }

    private func filesToCopyFor(document: BackupDocument) -> [String] {
        (document.tables["media"] ?? []).compactMap { row in
            if case .text(let name)? = row["file_name"] { return name }
            return nil
        }
    }

    private static func describe(_ v: SQLValue) -> String {
        switch v {
        case .text(let s): s
        case .integer(let i): String(i)
        case .real(let d): String(d)
        case .blob: "blob"
        case .null: "null"
        }
    }

    private func sealData(_ data: Data, key: SymmetricKey) throws -> Data {
        guard let combined = try AES.GCM.seal(data, using: key).combined else { throw StoreError.sealingFailed }
        return combined
    }

    private func openData(_ data: Data, key: SymmetricKey) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key)
    }
}
