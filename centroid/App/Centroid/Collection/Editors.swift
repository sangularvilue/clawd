import CentroidAppModel
import SwiftUI

/// Adding or editing a firearm. Only a display name is required.
struct FirearmEditor: View {
    enum Mode {
        case add
        case edit(Firearm)
    }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let mode: Mode
    @State private var draft: Firearm
    @State private var year: Int?
    @State private var barrel: Double?
    @State private var barrelUnit: EnteredLength.Unit = .inches
    @State private var factorySetup = true

    init(mode: Mode) {
        self.mode = mode
        switch mode {
        case .add:
            _draft = State(initialValue: Firearm(displayName: ""))
        case .edit(let f):
            _draft = State(initialValue: f)
            _year = State(initialValue: f.year)
            _barrel = State(initialValue: f.barrelLength?.value)
            _barrelUnit = State(initialValue: f.barrelLength?.unit ?? .inches)
        }
    }

    private var isAdding: Bool {
        if case .add = mode { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name (required)", text: $draft.displayName)
                    TextField("Manufacturer", text: textBinding($draft.manufacturer))
                    TextField("Model", text: textBinding($draft.model))
                    TextField("Variant", text: textBinding($draft.variant))
                    TextField("Chambering", text: textBinding($draft.chambering))
                } footer: {
                    Text("A nickname is enough. No serial number or proof of ownership is needed.")
                }
                Section {
                    OptionalNumberField(title: "Year", value: $year)
                    Toggle("Year is an estimate", isOn: $draft.yearIsEstimated)
                    HStack {
                        TextField("Barrel length", value: $barrel, format: .number)
                            .keyboardType(.decimalPad)
                        Picker("Unit", selection: $barrelUnit) {
                            Text("in").tag(EnteredLength.Unit.inches)
                            Text("mm").tag(EnteredLength.Unit.millimeters)
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 120)
                    }
                    Picker("Ownership", selection: $draft.ownership) {
                        ForEach(Ownership.allCases, id: \.self) { o in
                            Text(o.rawValue.capitalized).tag(o)
                        }
                    }
                }
                Section("Notes") {
                    TextField("Notes", text: textBinding($draft.notes), axis: .vertical)
                }
                if isAdding {
                    Section {
                        Toggle("Start with factory sights and grip", isOn: $factorySetup)
                    } footer: {
                        Text("Records a first setup so groups show what they were shot with. You can change it any time.")
                    }
                }
            }
            .themedBackground()
            .navigationTitle(isAdding ? "Add firearm" : "Edit firearm")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(draft.displayName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func save() {
        var f = draft
        f.displayName = f.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        f.year = year
        f.barrelLength = barrel.map { EnteredLength(value: $0, unit: barrelUnit) }
        let ok: Bool
        switch mode {
        case .add:
            let setup = factorySetup ? SetupDraft.starterItems.map(\.setupItem) : nil
            ok = CollectionModel(app: app).addFirearm(f, setup: setup) != nil
        case .edit:
            ok = app.perform { try $0.updateFirearm(f) } != nil
        }
        if ok { dismiss() }
    }
}

struct AccessoryEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let accessory: Accessory?
    @State private var draft: Accessory

    static let categories = ["Optic", "Sight", "Grip", "Stock", "Trigger", "Muzzle device", "Light", "Laser", "Mount", "Magazine", "Other"]

    init(accessory: Accessory?) {
        self.accessory = accessory
        _draft = State(initialValue: accessory ?? Accessory(category: "Optic", label: ""))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Label (required), such as “Red dot #2”", text: $draft.label)
                    Picker("Category", selection: $draft.category) {
                        ForEach(Self.categories + (Self.categories.contains(draft.category) ? [] : [draft.category]), id: \.self) { c in
                            Text(c).tag(c)
                        }
                    }
                    TextField("Manufacturer", text: textBinding($draft.manufacturer))
                    TextField("Model", text: textBinding($draft.model))
                } footer: {
                    Text("Each accessory is one physical item. Two identical products are two accessories with different labels.")
                }
                Section("Notes") {
                    TextField("Notes", text: textBinding($draft.notes), axis: .vertical)
                }
            }
            .themedBackground()
            .navigationTitle(accessory == nil ? "Add accessory" : "Edit accessory")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var a = draft
                        a.label = a.label.trimmingCharacters(in: .whitespacesAndNewlines)
                        let ok: Bool
                        if accessory == nil {
                            ok = app.perform { try $0.addAccessory(a) } != nil
                        } else {
                            ok = app.perform { try $0.updateAccessory(a) } != nil
                        }
                        if ok { dismiss() }
                    }
                    .disabled(draft.label.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

/// One visit: one or more actions, a scope, and at most one cost for the whole visit.
struct CareLogSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model: FirearmDetailModel
    @State private var kinds: Set<CareKind> = [.cleaned]
    @State private var scope: CareScope = .firearm
    @State private var accessories: Set<AccessoryID> = []
    @State private var performed = Date()
    @State private var timeKnown = true
    @State private var notes = ""
    @State private var provider = ""
    @State private var cost: Money?

    init(app: AppModel, firearm: Firearm) {
        _model = State(initialValue: FirearmDetailModel(app: app, firearm: firearm))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("What was done") {
                    ForEach(CareKind.allCases, id: \.self) { k in
                        let info = Format.careKind(k)
                        Toggle(isOn: Binding(
                            get: { kinds.contains(k) },
                            set: { if $0 { kinds.insert(k) } else { kinds.remove(k) } }
                        )) {
                            Label(info.title, systemImage: info.symbol)
                        }
                    }
                }
                Section {
                    Picker("Scope", selection: $scope) {
                        Text("Whole firearm").tag(CareScope.firearm)
                        Text("Partial").tag(CareScope.partial)
                        Text("Accessories only").tag(CareScope.accessoriesOnly)
                    }
                    if scope != .firearm {
                        ForEach(fittedAccessories) { a in
                            Toggle(a.label, isOn: Binding(
                                get: { accessories.contains(a.id) },
                                set: { if $0 { accessories.insert(a.id) } else { accessories.remove(a.id) } }
                            ))
                        }
                    }
                } footer: {
                    Text("Only a full cleaning of the whole firearm resets “since cleaning”. Partial work, inspections and accessory cleaning are recorded without resetting it.")
                }
                Section("When") {
                    Toggle("I know the time", isOn: $timeKnown)
                    DatePicker("Performed", selection: $performed, displayedComponents: timeKnown ? [.date, .hourAndMinute] : [.date])
                }
                Section("Details (optional)") {
                    TextField("Provider", text: $provider)
                    MoneyField(title: "Cost for the visit", money: $cost)
                    TextField("Notes", text: $notes, axis: .vertical)
                }
            }
            .themedBackground()
            .navigationTitle("Log care · \(model.firearm.displayName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let order = CareKind.allCases.filter { kinds.contains($0) }
                        model.logCare(order, scope: scope, accessories: Array(accessories),
                                      performed: timeKnown ? .exact(performed) : .day(performed),
                                      notes: notes, provider: provider, cost: cost)
                        dismiss()
                    }
                    .disabled(kinds.isEmpty)
                }
            }
            .task { model.refresh() }
        }
    }

    private var fittedAccessories: [Accessory] {
        let fitted = Set(model.currentSetup?.items.compactMap(\.accessoryID) ?? [])
        let list = app.accessories.filter { $0.archivedAt == nil }
        return list.filter { fitted.contains($0.id) } + list.filter { !fitted.contains($0.id) }
    }
}

struct ReminderEditor: View {
    @Environment(\.dismiss) private var dismiss
    let save: (ReminderBasis) -> Void
    @State private var byDate = true
    @State private var date = Calendar.current.date(byAdding: .month, value: 3, to: Date()) ?? Date()
    @State private var rounds: Int? = 500

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Remind", selection: $byDate) {
                        Text("On a date").tag(true)
                        Text("After rounds").tag(false)
                    }
                    .pickerStyle(.segmented)
                    if byDate {
                        DatePicker("Date", selection: $date, in: Date()..., displayedComponents: .date)
                    } else {
                        OptionalNumberField(title: "Rounds since cleaning", value: $rounds)
                    }
                } footer: {
                    Text("Notifications say only that a reminder is due, never which firearm. Reminders always show in Today, even with notifications off.")
                }
            }
            .navigationTitle("Reminder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if byDate {
                            save(.date(date))
                            Task { await ReminderNotifications.requestPermission() }
                        } else if let rounds {
                            save(.roundsSinceCleaning(rounds))
                        }
                        dismiss()
                    }
                    .disabled(!byDate && (rounds ?? 0) <= 0)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// Masked by default. Revealing or editing needs Face ID or the passcode, and the
/// details are hidden again when the screen goes away.
struct PrivateDetailsSection: View {
    let model: FirearmDetailModel
    @State private var editing: PrivateDetails?
    @State private var denied = false

    var body: some View {
        Section {
            if let details = model.revealedPrivate {
                ValueRow(label: "Serial", value: details.serial ?? "—")
                if let d = details.purchaseDate { ValueRow(label: "Purchased", value: Format.day.string(from: d)) }
                if let p = details.price { ValueRow(label: "Price", value: Format.money(p)) }
                if let s = details.seller { ValueRow(label: "Seller", value: s) }
                if let a = details.appraisal { ValueRow(label: "Appraisal", value: Format.money(a)) }
                if let n = details.notes { Text(n).font(.footnote) }
                HStack {
                    Button("Edit") { editing = details }
                    Spacer()
                    Button("Hide") { model.hidePrivate() }
                }
                .buttonStyle(.borderless)
            } else {
                Button {
                    Task {
                        if await DeviceAuthenticator().authenticate(reason: "Show private details") {
                            model.revealPrivate()
                        } else {
                            denied = true
                        }
                    }
                } label: {
                    Label(model.hasPrivateDetails ? "Show private details" : "Add private details", systemImage: "lock")
                }
                if denied { Text("Not authenticated.").font(.caption).foregroundStyle(.secondary) }
            }
        } header: {
            Text("Private details")
        } footer: {
            Text("Serial, purchase and appraisal details are encrypted on this iPhone and left out of ordinary exports and backups.")
        }
        .sheet(item: Binding(
            get: { editing.map(EditingPrivate.init) },
            set: { editing = $0?.details }
        )) { item in
            PrivateDetailsEditor(details: item.details) { model.savePrivate($0) }
        }
    }

    struct EditingPrivate: Identifiable {
        let details: PrivateDetails
        var id: Int { 0 }
    }
}

struct PrivateDetailsEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var details: PrivateDetails
    @State private var hasDate: Bool
    let save: (PrivateDetails) -> Void

    init(details: PrivateDetails, save: @escaping (PrivateDetails) -> Void) {
        _details = State(initialValue: details)
        _hasDate = State(initialValue: details.purchaseDate != nil)
        self.save = save
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Serial", text: textBinding($details.serial))
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .monospaced()
                } footer: {
                    Text("Kept exactly as typed, including hyphens and leading zeros. Never used to identify records.")
                }
                Section {
                    Toggle("Purchase date", isOn: $hasDate)
                    if hasDate {
                        DatePicker("Date", selection: Binding(get: { details.purchaseDate ?? Date() }, set: { details.purchaseDate = $0 }),
                                   displayedComponents: .date)
                    }
                    MoneyField(title: "Price", money: $details.price)
                    TextField("Seller", text: textBinding($details.seller))
                    MoneyField(title: "Appraisal", money: $details.appraisal)
                    TextField("Notes", text: textBinding($details.notes), axis: .vertical)
                }
            }
            .navigationTitle("Private details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var d = details
                        if !hasDate { d.purchaseDate = nil }
                        save(d)
                        dismiss()
                    }
                }
            }
        }
    }
}

/// A text binding over an optional string: empty means not recorded.
func textBinding(_ binding: Binding<String?>) -> Binding<String> {
    Binding(
        get: { binding.wrappedValue ?? "" },
        set: { binding.wrappedValue = $0.isEmpty ? nil : $0 }
    )
}
