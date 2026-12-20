import Foundation

public enum CareKind: String, Hashable, Codable, Sendable, CaseIterable {
    case cleaned, inspected, serviced, partReplaced = "part-replaced", other
}

public enum CareScope: String, Hashable, Codable, Sendable {
    /// The whole firearm.
    case firearm
    /// Part of the firearm, such as only the barrel.
    case partial
    /// Only accessories. Never resets the firearm's cleaning clock.
    case accessoriesOnly = "accessories-only"
}

/// Completed maintenance work. Several events can share a visit.
public struct CareEvent: Identifiable, Hashable, Codable, Sendable {
    public let id: CareEventID
    public var firearmID: FirearmID?
    public var accessoryIDs: [AccessoryID]
    public var kind: CareKind
    public var scope: CareScope
    public var performed: RecordedTime
    public var visitID: UUID?
    public var notes: String?
    public var provider: String?
    public let createdAt: Date

    public init(id: CareEventID = CareEventID(), firearmID: FirearmID?, accessoryIDs: [AccessoryID] = [], kind: CareKind, scope: CareScope = .firearm, performed: RecordedTime, visitID: UUID? = nil, notes: String? = nil, provider: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.firearmID = firearmID
        self.accessoryIDs = accessoryIDs
        self.kind = kind
        self.scope = scope
        self.performed = performed
        self.visitID = visitID
        self.notes = notes
        self.provider = provider
        self.createdAt = createdAt
    }

    /// Only a completed cleaning of the whole firearm resets the cleaning clock.
    public func isFullCleaning(of firearm: FirearmID) -> Bool {
        kind == .cleaned && scope == .firearm && firearmID == firearm
    }
}

/// The user's answer to "did this use come before or after that care?".
public struct CareOrderAnswer: Hashable, Codable, Sendable {
    public let usageEntryID: UsageEntryID
    public let careEventID: CareEventID
    public let usageCame: TemporalOrder

    public init(usageEntryID: UsageEntryID, careEventID: CareEventID, usageCame: TemporalOrder) {
        self.usageEntryID = usageEntryID
        self.careEventID = careEventID
        self.usageCame = usageCame
    }
}

public struct SinceCleaning: Hashable, Sendable {
    /// Nil when no cleaning is recorded: shown as "No cleaning recorded", never as zero.
    public let lastCleaning: CareEvent?
    /// Recorded rounds known to follow the last cleaning. Nil when there is none.
    public let rounds: RoundCount?
    /// The entries counted, so the user can inspect the figure.
    public let counted: [UsageEntryID]
    /// Same-day entries whose order relative to the cleaning is unclear. Ask the user.
    public let needsOrdering: [UsageEntryID]

    public var description: String {
        guard lastCleaning != nil, let rounds else { return "No cleaning recorded" }
        let base = rounds.recordedDescription + " since cleaning"
        return needsOrdering.isEmpty ? base : base + " · \(needsOrdering.count) to place"
    }
}

public enum CareLedger {
    /// The latest qualifying completed cleaning by performed time.
    public static func lastCleaning(of firearm: FirearmID, in events: [CareEvent]) -> CareEvent? {
        events.filter { $0.isFullCleaning(of: firearm) }
            .max { ($0.performed.instant, $0.createdAt) < ($1.performed.instant, $1.createdAt) }
    }

    public static func sinceCleaning(
        of firearm: FirearmID,
        usage: [UsageEntry],
        care: [CareEvent],
        answers: [CareOrderAnswer] = []
    ) -> SinceCleaning {
        guard let cleaning = lastCleaning(of: firearm, in: care) else {
            return SinceCleaning(lastCleaning: nil, rounds: nil, counted: [], needsOrdering: [])
        }
        var counted: [UsageEntry] = []
        var unclear: [UsageEntryID] = []
        for entry in usage where entry.firearmID == firearm && entry.source != .priorEstimate {
            var order = entry.time.order(relativeTo: cleaning.performed)
            if order == .unclear,
               let answer = answers.first(where: { $0.usageEntryID == entry.id && $0.careEventID == cleaning.id }) {
                order = answer.usageCame
            }
            switch order {
            case .after: counted.append(entry)
            case .before: break
            case .unclear: unclear.append(entry.id)
            }
        }
        return SinceCleaning(
            lastCleaning: cleaning,
            rounds: RoundCount(counted),
            counted: counted.sorted { $0.time.instant < $1.time.instant }.map(\.id),
            needsOrdering: unclear
        )
    }
}

// MARK: - Reminders

public enum ReminderBasis: Hashable, Codable, Sendable {
    case date(Date)
    case roundsSinceCleaning(Int)
}

public enum ReminderState: Hashable, Codable, Sendable {
    case active
    /// Seen. Stays listed but stops alerting. Not completed work.
    case acknowledged(at: Date)
    case snoozed(until: Date)
    /// Closed by a recorded care event. The reminder itself is never the record of work.
    case completed(by: CareEventID, at: Date)
}

/// An optional local reminder on a basis the user chose. There are no built-in intervals.
public struct Reminder: Identifiable, Hashable, Codable, Sendable {
    public let id: ReminderID
    public var firearmID: FirearmID?
    public var accessoryID: AccessoryID?
    /// Generic wording, safe for a lock screen.
    public var title: String
    public var basis: ReminderBasis
    public var state: ReminderState
    public let createdAt: Date

    public init(id: ReminderID = ReminderID(), firearmID: FirearmID?, accessoryID: AccessoryID? = nil, title: String = "Maintenance reminder", basis: ReminderBasis, state: ReminderState = .active, createdAt: Date = Date()) {
        self.id = id
        self.firearmID = firearmID
        self.accessoryID = accessoryID
        self.title = title
        self.basis = basis
        self.state = state
        self.createdAt = createdAt
    }

    public func isDue(now: Date, sinceCleaning: SinceCleaning?) -> Bool {
        switch state {
        case .completed: return false
        case .snoozed(let until) where until > now: return false
        default: break
        }
        switch basis {
        case .date(let date): return date <= now
        case .roundsSinceCleaning(let limit):
            guard let rounds = sinceCleaning?.rounds else { return false }
            return rounds.total >= limit
        }
    }

    /// Why the reminder exists, shown with it.
    public func basisDescription(sinceCleaning: SinceCleaning?) -> String {
        switch basis {
        case .date(let date):
            return "Set for \(ISO8601DateFormatter.dayOnly.string(from: date))"
        case .roundsSinceCleaning(let limit):
            let so = sinceCleaning?.rounds.map { "\($0.recordedDescription) since cleaning" } ?? "no cleaning recorded"
            return "After \(limit) rounds since cleaning (\(so))"
        }
    }
}

extension ISO8601DateFormatter {
    static let dayOnly: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withFullDate]
        return f
    }()
}

// MARK: - Expenses

public struct RecordLink: Hashable, Codable, Sendable {
    public let entityType: String
    public let entityID: String

    public init(entityType: String, entityID: String) {
        self.entityType = entityType
        self.entityID = entityID
    }

    public static func firearm(_ id: FirearmID) -> RecordLink { RecordLink(entityType: "firearm", entityID: id.description) }
    public static func session(_ id: SessionID) -> RecordLink { RecordLink(entityType: "session", entityID: id.description) }
    public static func care(_ id: CareEventID) -> RecordLink { RecordLink(entityType: "care", entityID: id.description) }
}

public struct Expense: Identifiable, Hashable, Codable, Sendable {
    public let id: ExpenseID
    public var amount: Money
    public var category: String
    public var incurredAt: Date?
    public var notes: String?
    public var links: Set<RecordLink>
    public let createdAt: Date

    public init(id: ExpenseID = ExpenseID(), amount: Money, category: String, incurredAt: Date? = nil, notes: String? = nil, links: Set<RecordLink> = [], createdAt: Date = Date()) {
        self.id = id
        self.amount = amount
        self.category = category
        self.incurredAt = incurredAt
        self.notes = notes
        self.links = links
        self.createdAt = createdAt
    }
}

public enum ExpenseLedger {
    /// Totals per currency of expenses linked to any of `records`. An expense linked to
    /// several of them, such as an invoice for a service and its parts, counts once.
    public static func totals(_ expenses: [Expense], linkedTo records: Set<RecordLink>) -> [String: Int] {
        expenses
            .filter { !$0.links.isDisjoint(with: records) }
            .reduce(into: [:]) { $0[$1.amount.currency, default: 0] += $1.amount.minorUnits }
    }
}
