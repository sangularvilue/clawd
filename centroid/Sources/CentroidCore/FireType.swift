import Foundation

/// The course of fire a group was shot under: slow, timed or rapid fire, or the
/// shooter's own name for a stage. It is a tag for finding and comparing groups;
/// nothing is scored or checked against it.
public enum FireType: Hashable, Sendable {
    case slow, timed, rapid
    /// A name the standard kinds do not cover, such as "Sustained" or "Stage 3".
    case custom(String)

    public static let standard: [FireType] = [.slow, .timed, .rapid]

    /// Reads typed text. Text that names a standard kind ("rapid", "Rapid fire")
    /// becomes that kind, and text that matches a known custom name in another case
    /// takes the known spelling, so one tag is not split in two. Blank text is nil.
    public init?(named text: String, matching known: [FireType] = []) {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let folded = name.lowercased()
        if let s = Self.standard.first(where: { $0.storageKey == folded || $0.label.lowercased() == folded }) {
            self = s
        } else if let k = known.first(where: { $0.isCustom && $0.label.lowercased() == folded }) {
            self = k
        } else {
            self = .custom(name)
        }
    }

    /// The stored form: "slow", "timed", "rapid" or "custom:<name>".
    public var storageKey: String {
        switch self {
        case .slow: "slow"
        case .timed: "timed"
        case .rapid: "rapid"
        case .custom(let name): "custom:" + name
        }
    }

    public init?(storageKey: String) {
        switch storageKey {
        case "slow": self = .slow
        case "timed": self = .timed
        case "rapid": self = .rapid
        default:
            guard storageKey.hasPrefix("custom:") else { return nil }
            let name = String(storageKey.dropFirst("custom:".count))
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            self = .custom(name)
        }
    }

    public var label: String {
        switch self {
        case .slow: "Slow fire"
        case .timed: "Timed fire"
        case .rapid: "Rapid fire"
        case .custom(let name): name
        }
    }

    public var isCustom: Bool {
        if case .custom = self { return true }
        return false
    }
}

extension FireType: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let key = try c.decode(String.self)
        guard let value = FireType(storageKey: key) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unknown fire type \(key)")
        }
        self = value
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(storageKey)
    }
}
