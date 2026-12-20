import Foundation

/// A stable random identifier, typed by the record it names.
///
/// Identifiers are generated once and never derived from user data: a serial number,
/// a name or a file name never serves as an identifier.
public struct Identifier<Owner>: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    public let uuid: UUID

    public init() { uuid = UUID() }
    public init(_ uuid: UUID) { self.uuid = uuid }

    public init?(_ string: String) {
        guard let uuid = UUID(uuidString: string) else { return nil }
        self.uuid = uuid
    }

    public var description: String { uuid.uuidString.lowercased() }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.description < rhs.description }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let s = try c.decode(String.self)
        guard let uuid = UUID(uuidString: s) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid identifier \(s)")
        }
        self.uuid = uuid
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}

public typealias FirearmID = Identifier<Firearm>
public typealias AccessoryID = Identifier<Accessory>
public typealias SetupRevisionID = Identifier<SetupRevision>
public typealias SessionID = Identifier<Session>
public typealias SheetID = Identifier<Sheet>
public typealias BullID = Identifier<Bull>
public typealias GroupID = Identifier<ShotGroup>
public typealias CaptureID = Identifier<Capture>
public typealias AnalysisID = Identifier<Analysis>
public typealias ObservationID = Identifier<ShotObservation>
public typealias UsageEntryID = Identifier<UsageEntry>
public typealias CareEventID = Identifier<CareEvent>
public typealias ReminderID = Identifier<Reminder>
public typealias ExpenseID = Identifier<Expense>
public typealias AuditEventID = Identifier<AuditEvent>

public enum MediaTag {}
public typealias MediaID = Identifier<MediaTag>
public enum AuditBatchTag {}
public typealias AuditBatchID = Identifier<AuditBatchTag>
