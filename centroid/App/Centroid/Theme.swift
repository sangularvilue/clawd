import CentroidAppModel
import SwiftUI
import UIKit

/// Charcoal, warm white and muted orange. Every color adapts to light mode and to
/// Increase Contrast, and no state is shown by color alone.
enum Theme {
    static let accent = dynamic(
        light: (0.70, 0.38, 0.15), dark: (0.89, 0.57, 0.32),
        lightHigh: (0.52, 0.25, 0.05), darkHigh: (1.00, 0.70, 0.45)
    )
    static let canvas = dynamic(
        light: (0.965, 0.950, 0.925), dark: (0.110, 0.110, 0.118),
        lightHigh: (1, 1, 1), darkHigh: (0, 0, 0)
    )
    static let card = dynamic(
        light: (1.000, 0.992, 0.980), dark: (0.170, 0.170, 0.180),
        lightHigh: (1, 1, 1), darkHigh: (0.12, 0.12, 0.12)
    )
    static let good = dynamic(
        light: (0.27, 0.47, 0.32), dark: (0.55, 0.76, 0.58),
        lightHigh: (0.12, 0.35, 0.18), darkHigh: (0.70, 0.92, 0.72)
    )
    static let mark = dynamic(
        light: (0.86, 0.36, 0.08), dark: (1.00, 0.55, 0.20),
        lightHigh: (0.75, 0.20, 0.00), darkHigh: (1.00, 0.65, 0.30)
    )
    static let calibration = Color(red: 0.20, green: 0.62, blue: 0.86)

    private static func dynamic(
        light: (Double, Double, Double), dark: (Double, Double, Double),
        lightHigh: (Double, Double, Double), darkHigh: (Double, Double, Double)
    ) -> Color {
        Color(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let isHigh = traits.accessibilityContrast == .high
            let c = isDark ? (isHigh ? darkHigh : dark) : (isHigh ? lightHigh : light)
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
}

enum Appearance: String, CaseIterable, Identifiable {
    case dark, light, system

    var id: Self { self }

    var title: String {
        switch self {
        case .dark: "Charcoal"
        case .light: "Light"
        case .system: "Match iPhone"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .dark: .dark
        case .light: .light
        case .system: nil
        }
    }
}

enum SettingsKey {
    static let appearance = "appearance"
    static let lockEnabled = "lockEnabled"
    static let lockTimeout = "lockTimeout"
    static let analyticsFilters = "analyticsFilters"
}

extension StatusLabel.Tone {
    var color: Color {
        switch self {
        case .neutral: .secondary
        case .attention: Theme.accent
        case .good: Theme.good
        }
    }
}

/// A status as a symbol and words.
struct StatusBadge: View {
    let status: StatusLabel

    var body: some View {
        Label(status.text, systemImage: status.symbol)
            .font(.caption.weight(.medium))
            .foregroundStyle(status.tone.color)
            .labelStyle(.titleAndIcon)
    }
}

/// A small capsule for distance and setup badges.
struct BadgeTag: View {
    let text: String
    var symbol: String?

    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(text)
        }
        .font(.caption2.weight(.medium))
        .monospacedDigit()
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(Theme.accent.opacity(0.14)))
        .foregroundStyle(.primary)
    }
}

/// A label and a value with tabular figures, for counters and metrics.
struct ValueRow: View {
    let label: String
    let value: String

    var body: some View {
        LabeledContent(label) {
            Text(value).monospacedDigit().foregroundStyle(.primary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A preview of a stored photo, decoded off the main thread and cached.
struct MediaThumbnail: View {
    @Environment(AppModel.self) private var app
    let media: MediaID?
    var maxPixel = 360
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Theme.card)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .clipped()
        .accessibilityHidden(true)
        .task(id: media) {
            guard let media else { image = nil; return }
            image = await Thumbnails.shared.image(for: media, maxPixel: maxPixel, store: app.store)
        }
    }
}

/// Distance as entered, with its unit. Empty means unknown, never zero.
struct DistanceField: View {
    @Binding var distance: ShootingDistance?
    @State private var text = ""
    @State private var unit: LengthUnit = .yards

    var body: some View {
        HStack {
            TextField("Unknown", text: $text)
                .keyboardType(.decimalPad)
                .monospacedDigit()
                .accessibilityLabel("Distance")
            Picker("Unit", selection: $unit) {
                ForEach(LengthUnit.allCases, id: \.self) { u in
                    Text(u.rawValue).tag(u)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 160)
        }
        .onAppear {
            if let distance {
                text = Self.number(distance.enteredValue)
                unit = distance.unit
            }
        }
        .onChange(of: text) { update() }
        .onChange(of: unit) { update() }
    }

    private func update() {
        let value = Double(text.replacingOccurrences(of: ",", with: "."))
        distance = value.flatMap { ShootingDistance($0, unit) }
    }

    static func number(_ v: Double) -> String {
        v.rounded() == v ? String(Int(v)) : String(v)
    }
}

/// A course of fire and its time limit: a standard kind, a label used before, or a new one.
struct FireTypeFields: View {
    @Binding var fireType: FireType?
    @Binding var timeLimit: TimeInterval?
    /// Standard kinds, then custom labels already in use.
    let choices: [FireType]
    @State private var typingOther = false
    @State private var otherName = ""

    private enum Choice: Hashable { case unset, kind(FireType), other }

    private var options: [FireType] {
        guard let fireType, !choices.contains(fireType) else { return choices }
        return choices + [fireType]
    }

    private var selection: Binding<Choice> {
        Binding(
            get: { typingOther ? .other : (fireType.map { Choice.kind($0) } ?? .unset) },
            set: { choice in
                switch choice {
                case .unset:
                    typingOther = false
                    fireType = nil
                case .kind(let t):
                    typingOther = false
                    fireType = t
                case .other:
                    typingOther = true
                    otherName = ""
                    fireType = nil
                }
            }
        )
    }

    var body: some View {
        Picker("Course of fire", selection: selection) {
            Text("Not set").tag(Choice.unset)
            ForEach(options, id: \.storageKey) { t in
                Text(t.label).tag(Choice.kind(t))
            }
            Text("Other…").tag(Choice.other)
        }
        if typingOther {
            TextField("Label, such as Sustained", text: $otherName)
                .textInputAutocapitalization(.words)
                .onChange(of: otherName) { _, name in
                    fireType = FireType(named: name, matching: choices)
                }
        }
        SecondsField(seconds: $timeLimit)
    }
}

/// A time limit in seconds. Empty means none.
struct SecondsField: View {
    @Binding var seconds: TimeInterval?
    @State private var text = ""

    var body: some View {
        LabeledContent("Time limit") {
            HStack(spacing: 4) {
                TextField("None", text: $text)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                Text("s").foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Time limit in seconds")
        .onAppear { text = seconds.map { DistanceField.number($0) } ?? "" }
        .onChange(of: text) { _, value in
            let parsed = Double(value.replacingOccurrences(of: ",", with: "."))
            seconds = parsed.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        }
    }
}

/// An optional whole number. Empty means not recorded.
struct OptionalNumberField: View {
    let title: String
    @Binding var value: Int?

    var body: some View {
        TextField(title, value: $value, format: .number)
            .keyboardType(.numberPad)
            .monospacedDigit()
    }
}

/// A money amount entered in the device currency.
struct MoneyField: View {
    let title: String
    @Binding var money: Money?
    @State private var amount: Decimal?

    static var currency: String { Locale.current.currency?.identifier ?? "USD" }

    /// Minor units per major unit for the currency: 100 for dollars, 1 for yen.
    static var scale: Decimal {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = currency
        var s = Decimal(1)
        for _ in 0..<f.maximumFractionDigits { s *= 10 }
        return s
    }

    var body: some View {
        TextField(title, value: $amount, format: .currency(code: Self.currency))
            .keyboardType(.decimalPad)
            .monospacedDigit()
            .onAppear {
                if let money { amount = Decimal(money.minorUnits) / Self.scale }
            }
            .onChange(of: amount) {
                guard let amount else { money = nil; return }
                let minor = NSDecimalNumber(decimal: amount * Self.scale).rounding(accordingToBehavior: nil).intValue
                money = Money(minorUnits: minor, currency: Self.currency)
            }
    }
}

extension View {
    /// Charcoal or warm-white background behind lists and forms.
    func themedBackground() -> some View {
        scrollContentBackground(.hidden).background(Theme.canvas)
    }
}

extension ScenePhase {
    var value: ScenePhaseValue {
        switch self {
        case .active: .active
        case .inactive: .inactive
        case .background: .background
        @unknown default: .inactive
        }
    }
}

extension Firearm {
    var subtitle: String {
        [manufacturer, model, chambering].compactMap { $0 }.joined(separator: " · ")
    }
}
