import Foundation

/// One field-level change to historical data, kept so the change can be inspected
/// and undone. Every change made together shares a batch.
public struct AuditEvent: Identifiable, Hashable, Codable, Sendable {
    public let id: AuditEventID
    public let batchID: AuditBatchID
    public let kind: String
    public let entityType: String
    public let entityID: String
    public let field: String
    /// JSON of the value before and after.
    public let before: String?
    public let after: String?
    public let actor: String
    public let at: Date
    /// Set when this event reverses an earlier batch.
    public let undoes: AuditBatchID?

    public init(id: AuditEventID = AuditEventID(), batchID: AuditBatchID, kind: String, entityType: String, entityID: String, field: String, before: String?, after: String?, actor: String, at: Date, undoes: AuditBatchID? = nil) {
        self.id = id
        self.batchID = batchID
        self.kind = kind
        self.entityType = entityType
        self.entityID = entityID
        self.field = field
        self.before = before
        self.after = after
        self.actor = actor
        self.at = at
        self.undoes = undoes
    }
}
