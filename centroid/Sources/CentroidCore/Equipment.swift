import Foundation

public enum Ownership: String, Hashable, Codable, Sendable, CaseIterable {
    case owned, borrowed, rental
}

public enum ItemStatus: String, Hashable, Codable, Sendable, CaseIterable {
    case active, sold, retired, returned, lost
}

/// A length as the user entered it, such as a barrel length in inches.
public struct EnteredLength: Hashable, Codable, Sendable {
    public enum Unit: String, Hashable, Codable, Sendable { case millimeters = "mm", inches = "in" }
    public let value: Double
    public let unit: Unit

    public init(value: Double, unit: Unit) {
        self.value = value
        self.unit = unit
    }

    public var millimeters: Double { unit == .inches ? value * 25.4 : value }
}

public struct Money: Hashable, Codable, Sendable {
    /// Amount in the currency's minor unit, such as cents.
    public let minorUnits: Int
    /// ISO 4217 code.
    public let currency: String

    public init(minorUnits: Int, currency: String) {
        self.minorUnits = minorUnits
        self.currency = currency
    }
}

/// A firearm in the collection. Only a display name is required.
public struct Firearm: Identifiable, Hashable, Codable, Sendable {
    public let id: FirearmID
    public var displayName: String
    public var manufacturer: String?
    public var model: String?
    public var variant: String?
    public var chambering: String?
    public var year: Int?
    public var yearIsEstimated: Bool
    public var barrelLength: EnteredLength?
    public var ownership: Ownership
    public var status: ItemStatus
    public var notes: String?
    public var coverMediaID: MediaID?
    public let createdAt: Date
    /// Archived items leave the active gallery but keep every historical result.
    public var archivedAt: Date?

    public init(
        id: FirearmID = FirearmID(),
        displayName: String,
        manufacturer: String? = nil,
        model: String? = nil,
        variant: String? = nil,
        chambering: String? = nil,
        year: Int? = nil,
        yearIsEstimated: Bool = false,
        barrelLength: EnteredLength? = nil,
        ownership: Ownership = .owned,
        status: ItemStatus = .active,
        notes: String? = nil,
        coverMediaID: MediaID? = nil,
        createdAt: Date = Date(),
        archivedAt: Date? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.manufacturer = manufacturer
        self.model = model
        self.variant = variant
        self.chambering = chambering
        self.year = year
        self.yearIsEstimated = yearIsEstimated
        self.barrelLength = barrelLength
        self.ownership = ownership
        self.status = status
        self.notes = notes
        self.coverMediaID = coverMediaID
        self.createdAt = createdAt
        self.archivedAt = archivedAt
    }
}

/// Optional sensitive details. Stored sealed, masked in the interface, and left out of
/// ordinary exports. The serial is free text so hyphens and leading zeros survive.
public struct PrivateDetails: Hashable, Codable, Sendable {
    public var serial: String?
    public var purchaseDate: Date?
    public var price: Money?
    public var seller: String?
    public var appraisal: Money?
    public var notes: String?
    public var receiptMediaIDs: [MediaID]

    public init(
        serial: String? = nil,
        purchaseDate: Date? = nil,
        price: Money? = nil,
        seller: String? = nil,
        appraisal: Money? = nil,
        notes: String? = nil,
        receiptMediaIDs: [MediaID] = []
    ) {
        self.serial = serial
        self.purchaseDate = purchaseDate
        self.price = price
        self.seller = seller
        self.appraisal = appraisal
        self.notes = notes
        self.receiptMediaIDs = receiptMediaIDs
    }

    /// For display while masked: the last two characters of the serial.
    public var maskedSerial: String? {
        guard let serial, !serial.isEmpty else { return nil }
        return String(repeating: "•", count: max(0, serial.count - 2)) + serial.suffix(2)
    }
}

/// An individual accessory. Two identical products are two accessories with their own
/// identifiers, told apart by `label`.
public struct Accessory: Identifiable, Hashable, Codable, Sendable {
    public let id: AccessoryID
    public var category: String
    public var manufacturer: String?
    public var model: String?
    public var label: String
    public var status: ItemStatus
    public var notes: String?
    public let createdAt: Date
    public var archivedAt: Date?

    public init(
        id: AccessoryID = AccessoryID(),
        category: String,
        manufacturer: String? = nil,
        model: String? = nil,
        label: String,
        status: ItemStatus = .active,
        notes: String? = nil,
        createdAt: Date = Date(),
        archivedAt: Date? = nil
    ) {
        self.id = id
        self.category = category
        self.manufacturer = manufacturer
        self.model = model
        self.label = label
        self.status = status
        self.notes = notes
        self.createdAt = createdAt
        self.archivedAt = archivedAt
    }
}

/// A position on a firearm that a component fills.
public struct Slot: RawRepresentable, Hashable, Codable, Sendable, Comparable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let optic = Slot(rawValue: "optic")
    public static let frontSight = Slot(rawValue: "front-sight")
    public static let rearSight = Slot(rawValue: "rear-sight")
    public static let grip = Slot(rawValue: "grip")
    public static let stock = Slot(rawValue: "stock")
    public static let trigger = Slot(rawValue: "trigger")
    public static let barrel = Slot(rawValue: "barrel")
    public static let muzzle = Slot(rawValue: "muzzle")
    public static let light = Slot(rawValue: "light")
    public static let laser = Slot(rawValue: "laser")
    public static let mount = Slot(rawValue: "mount")
    public static let magazine = Slot(rawValue: "magazine")
    public static let other = Slot(rawValue: "other")

    /// Slots reported together in a difference summary: "sights unchanged".
    public var family: String {
        switch self {
        case .frontSight, .rearSight: "sights"
        case .muzzle: "muzzle device"
        default: rawValue.replacingOccurrences(of: "-", with: " ")
        }
    }

    public static func < (lhs: Slot, rhs: Slot) -> Bool { lhs.rawValue < rhs.rawValue }
}

public enum ComponentState: String, Hashable, Codable, Sendable, CaseIterable {
    /// The part the firearm shipped with. Needs no inventory entry.
    case factory
    /// A replacement or addition, usually a tracked accessory.
    case aftermarket
    /// Deliberately not fitted.
    case absent
    /// Not recorded.
    case unknown
}

/// One component in a setup revision, with its label frozen as displayed at capture.
public struct SetupItem: Hashable, Codable, Sendable {
    public let slot: Slot
    public let state: ComponentState
    /// Set for a tracked physical accessory, which can be installed on one firearm at a time.
    public let accessoryID: AccessoryID?
    public let label: String
    public let settingsNote: String?
    /// Marked by the user as relevant for quick comparisons. Every item is recorded either way.
    public let flaggedForComparison: Bool

    public init(
        slot: Slot,
        state: ComponentState,
        accessoryID: AccessoryID? = nil,
        label: String,
        settingsNote: String? = nil,
        flaggedForComparison: Bool = false
    ) {
        self.slot = slot
        self.state = state
        self.accessoryID = accessoryID
        self.label = label
        self.settingsNote = settingsNote
        self.flaggedForComparison = flaggedForComparison
    }

    public static func factory(_ slot: Slot, _ label: String = "Factory") -> SetupItem {
        SetupItem(slot: slot, state: .factory, label: label)
    }

    public static func accessory(_ slot: Slot, _ accessory: Accessory, flagged: Bool = false) -> SetupItem {
        SetupItem(slot: slot, state: .aftermarket, accessoryID: accessory.id, label: accessory.label, flaggedForComparison: flagged)
    }

    /// The component's identity for combination keys. Labels and settings notes are not
    /// part of it, so renaming an accessory does not split a recurring combination.
    public var combinationToken: String {
        let component: String
        switch state {
        case .factory: component = "factory"
        case .absent: component = "absent"
        case .unknown: component = "unknown"
        case .aftermarket:
            component = accessoryID.map { "acc:\($0)" }
                ?? "untracked:" + label.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return "\(slot.rawValue)=\(component)"
    }
}

/// An immutable snapshot of a firearm's configuration from `effectiveAt` onward.
///
/// Groups pin a revision at capture; nothing that happens to the collection afterwards
/// (renaming, moving an accessory, archiving) changes what an old scorecard shows.
public struct SetupRevision: Identifiable, Hashable, Codable, Sendable {
    public let id: SetupRevisionID
    public let firearmID: FirearmID
    public let parentID: SetupRevisionID?
    /// The firearm's display name when this revision was saved.
    public let firearmLabel: String
    public let name: String
    public let changeNote: String?
    public let effectiveAt: Date
    public let createdAt: Date
    public let items: [SetupItem]
    public let photoMediaID: MediaID?

    public init(
        id: SetupRevisionID = SetupRevisionID(),
        firearmID: FirearmID,
        parentID: SetupRevisionID?,
        firearmLabel: String,
        name: String,
        changeNote: String? = nil,
        effectiveAt: Date,
        createdAt: Date = Date(),
        items: [SetupItem],
        photoMediaID: MediaID? = nil
    ) {
        self.id = id
        self.firearmID = firearmID
        self.parentID = parentID
        self.firearmLabel = firearmLabel
        self.name = name
        self.changeNote = changeNote
        self.effectiveAt = effectiveAt
        self.createdAt = createdAt
        self.items = items
        self.photoMediaID = photoMediaID
    }

    /// Identical for any two revisions with the same components, so a return to an
    /// earlier combination can be compared with it.
    public var combinationKey: String {
        items.map(\.combinationToken).sorted().joined(separator: ";")
    }

    public var accessoryIDs: Set<AccessoryID> { Set(items.compactMap(\.accessoryID)) }
}
