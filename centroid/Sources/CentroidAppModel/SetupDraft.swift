import Foundation

/// An editable copy of a setup. Saving it creates a new revision; the original is untouched.
public struct SetupDraft: Hashable, Sendable {
    public struct Item: Identifiable, Hashable, Sendable {
        public let id: UUID
        public var slot: Slot
        public var state: ComponentState
        public var accessoryID: AccessoryID?
        public var label: String
        public var settingsNote: String
        public var flagged: Bool

        public init(id: UUID = UUID(), slot: Slot, state: ComponentState, accessoryID: AccessoryID? = nil, label: String, settingsNote: String = "", flagged: Bool = false) {
            self.id = id
            self.slot = slot
            self.state = state
            self.accessoryID = accessoryID
            self.label = label
            self.settingsNote = settingsNote
            self.flagged = flagged
        }

        init(_ item: SetupItem) {
            self.init(slot: item.slot, state: item.state, accessoryID: item.accessoryID, label: item.label,
                      settingsNote: item.settingsNote ?? "", flagged: item.flaggedForComparison)
        }

        public var setupItem: SetupItem {
            SetupItem(
                slot: slot, state: state, accessoryID: state == .aftermarket ? accessoryID : nil,
                label: label.nilIfBlank ?? Self.defaultLabel(state), settingsNote: settingsNote.nilIfBlank,
                flaggedForComparison: flagged
            )
        }

        static func defaultLabel(_ state: ComponentState) -> String {
            switch state {
            case .factory: "Factory"
            case .aftermarket: "Aftermarket"
            case .absent: "None"
            case .unknown: "Unknown"
            }
        }
    }

    public var firearm: Firearm
    public var name: String
    public var note: String
    public var items: [Item]
    public let basedOn: SetupRevision?

    public init(firearm: Firearm, revision: SetupRevision?) {
        self.firearm = firearm
        basedOn = revision
        name = revision?.name ?? "Factory"
        note = ""
        items = revision?.items.map(Item.init) ?? SetupDraft.starterItems
    }

    /// A new firearm starts with factory sights and grip, which need no inventory entries.
    public static let starterItems: [Item] = [
        Item(slot: .frontSight, state: .factory, label: "Factory front sight"),
        Item(slot: .rearSight, state: .factory, label: "Factory rear sight"),
        Item(slot: .grip, state: .factory, label: "Factory grip"),
    ]

    /// Slots offered when adding a component, in display order.
    public static let slots: [Slot] = [.optic, .frontSight, .rearSight, .mount, .grip, .stock, .trigger, .barrel, .muzzle, .light, .laser, .magazine, .other]

    public var setupItems: [SetupItem] { items.map(\.setupItem) }

    /// Uses a tracked accessory in a slot, replacing whatever was there.
    public mutating func fit(_ accessory: Accessory, in slot: Slot) {
        items.removeAll { $0.slot == slot }
        items.append(Item(slot: slot, state: .aftermarket, accessoryID: accessory.id, label: accessory.label))
    }

    public mutating func add(_ slot: Slot) {
        items.append(Item(slot: slot, state: .factory, label: "Factory \(slot.family)"))
    }

    public mutating func remove(_ id: Item.ID) {
        items.removeAll { $0.id == id }
    }

    /// "Grip changed · sights unchanged", against the revision this draft started from.
    public var differenceSummary: String {
        let candidate = SetupRevision(firearmID: firearm.id, parentID: nil, firearmLabel: firearm.displayName, name: name, effectiveAt: Date(), items: setupItems)
        return SetupDifference(from: basedOn, to: candidate).summary
    }

    public var hasChanges: Bool {
        guard let basedOn else { return true }
        return basedOn.items != setupItems || basedOn.name != name
    }
}

extension Slot {
    public var displayName: String {
        switch self {
        case .frontSight: "Front sight"
        case .rearSight: "Rear sight"
        case .muzzle: "Muzzle device"
        default: rawValue.prefix(1).uppercased() + rawValue.dropFirst().replacingOccurrences(of: "-", with: " ")
        }
    }
}

extension ComponentState {
    public var displayName: String {
        switch self {
        case .factory: "Factory"
        case .aftermarket: "Aftermarket"
        case .absent: "Not fitted"
        case .unknown: "Unknown"
        }
    }
}
