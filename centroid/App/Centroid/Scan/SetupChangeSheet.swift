import CentroidAppModel
import SwiftUI

/// Edits a setup as a new revision. Defaults to "From next group" and previews exactly
/// which records change before anything is saved.
struct SetupChangeSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State var draft: SetupDraft
    /// The group "This group only" applies to.
    let lastGroup: ShotGroup?
    /// Groups offered for "Selected previous groups".
    let previousGroups: [ShotGroup]
    var onApplied: () -> Void = {}

    enum ScopeChoice: String, CaseIterable, Identifiable {
        case fromNextGroup, thisGroupOnly, selectedPrevious
        var id: Self { self }
        var title: String {
            switch self {
            case .fromNextGroup: "From next group"
            case .thisGroupOnly: "This group only"
            case .selectedPrevious: "Selected previous groups"
            }
        }
    }

    @State private var choice: ScopeChoice = .fromNextGroup
    @State private var selected: Set<GroupID> = []
    @State private var confirmMove = false
    @State private var plan: SetupChangePlan?
    @State private var problem: StoreError?

    init(draft: SetupDraft, lastGroup: ShotGroup? = nil, previousGroups: [ShotGroup] = [], onApplied: @escaping () -> Void = {}) {
        _draft = State(initialValue: draft)
        self.lastGroup = lastGroup
        self.previousGroups = previousGroups
        self.onApplied = onApplied
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Setup name", text: $draft.name)
                    TextField("What changed and why (optional)", text: $draft.note, axis: .vertical)
                } footer: {
                    Text(draft.differenceSummary)
                }

                Section("Components") {
                    ForEach($draft.items) { $item in
                        SetupItemEditor(item: $item, accessories: app.accessories.filter { $0.archivedAt == nil })
                    }
                    .onDelete { draft.items.remove(atOffsets: $0) }
                    Menu {
                        ForEach(SetupDraft.slots, id: \.self) { slot in
                            Button(slot.displayName) { draft.add(slot) }
                        }
                    } label: {
                        Label("Add component", systemImage: "plus")
                    }
                    if !app.accessories.isEmpty {
                        Menu {
                            ForEach(app.accessories.filter { $0.archivedAt == nil }) { accessory in
                                Menu(accessory.label) {
                                    ForEach(SetupDraft.slots, id: \.self) { slot in
                                        Button("As \(slot.displayName.lowercased())") { draft.fit(accessory, in: slot) }
                                    }
                                }
                            }
                        } label: {
                            Label("Fit a tracked accessory", systemImage: "link")
                        }
                    }
                }

                Section {
                    Picker("Applies to", selection: $choice) {
                        ForEach(ScopeChoice.allCases) { c in
                            Text(c.title).tag(c)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    if choice == .selectedPrevious {
                        if previousGroups.isEmpty {
                            Text("No earlier groups with this firearm in this session.").foregroundStyle(.secondary)
                        }
                        ForEach(previousGroups) { g in
                            Button {
                                if selected.contains(g.id) { selected.remove(g.id) } else { selected.insert(g.id) }
                            } label: {
                                HStack {
                                    Image(systemName: selected.contains(g.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected.contains(g.id) ? Theme.accent : Color.secondary)
                                    Text("Group at \(Format.time.string(from: g.startedAt)) · \(Format.distance(g.distance))")
                                        .foregroundStyle(.primary)
                                }
                            }
                            .accessibilityAddTraits(selected.contains(g.id) ? .isSelected : [])
                        }
                    }
                } header: {
                    Text("Applies to")
                } footer: {
                    Text(scopeFooter)
                }

                Section("Preview") {
                    if let plan {
                        PlanPreview(plan: plan, app: app)
                    } else if let problem {
                        Label(AppModel.describe(problem), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(Theme.accent)
                        if case .planning(.installationConflict) = problem {
                            Toggle("Move it to this firearm", isOn: $confirmMove)
                        }
                    } else {
                        Text("Make a change to preview it.").foregroundStyle(.secondary)
                    }
                }
            }
            .themedBackground()
            .navigationTitle(draft.firearm.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let plan, app.apply(plan) {
                            onApplied()
                            dismiss()
                        }
                    }
                    .disabled(plan == nil || !draft.hasChanges)
                }
            }
            .onAppear { replan() }
            .onChange(of: draft) { replan() }
            .onChange(of: choice) { replan() }
            .onChange(of: selected) { replan() }
            .onChange(of: confirmMove) { replan() }
        }
    }

    private var scope: SetupChangeScope? {
        switch choice {
        case .fromNextGroup: return .fromNextGroup
        case .thisGroupOnly: return lastGroup.map { .thisGroupOnly($0.id) }
        case .selectedPrevious: return selected.isEmpty ? nil : .selectedPreviousGroups(Array(selected))
        }
    }

    private var scopeFooter: String {
        switch choice {
        case .fromNextGroup: "Groups already recorded keep the setup they were shot with."
        case .thisGroupOnly: lastGroup == nil ? "There is no group yet in this session." : "Only the latest group changes. The next group goes back to the current setup."
        case .selectedPrevious: "The chosen groups are corrected and the change is logged. You can undo it from each group."
        }
    }

    private func replan() {
        guard draft.hasChanges, let scope else {
            plan = nil
            problem = nil
            return
        }
        switch app.planSetupChange(draft, scope: scope, confirmMove: confirmMove) {
        case .success(let p):
            plan = p
            problem = nil
        case .failure(let e):
            plan = nil
            problem = e
        }
    }
}

struct SetupItemEditor: View {
    @Binding var item: SetupDraft.Item
    let accessories: [Accessory]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(item.slot.displayName).font(.subheadline.weight(.semibold))
                Spacer()
                Picker("State", selection: $item.state) {
                    ForEach(ComponentState.allCases, id: \.self) { state in
                        Text(state.displayName).tag(state)
                    }
                }
                .labelsHidden()
            }
            if item.state != .absent {
                TextField("Description", text: $item.label)
            }
            if item.state == .aftermarket && !accessories.isEmpty {
                Picker("Tracked accessory", selection: $item.accessoryID) {
                    Text("Not tracked").tag(AccessoryID?.none)
                    ForEach(accessories) { a in
                        Text(a.label).tag(Optional(a.id))
                    }
                }
            }
            TextField("Settings, such as zero or height (optional)", text: $item.settingsNote)
                .font(.footnote)
            Toggle("Compare by this component", isOn: $item.flagged)
                .font(.footnote)
        }
        .padding(.vertical, 4)
    }
}

/// What a setup change will do, in plain terms.
struct PlanPreview: View {
    let plan: SetupChangePlan
    let app: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(plan.revisions) { r in
                Label("New revision “\(r.name)” from \(Format.dayAndTime.string(from: r.effectiveAt))", systemImage: "plus.circle")
            }
            ForEach(plan.closures) { r in
                Label("Removes a moved accessory from \(r.firearmLabel)", systemImage: "arrow.right.circle")
            }
            if plan.repins.isEmpty {
                Label("No recorded groups change", systemImage: "checkmark.circle")
            } else {
                Label("\(Format.groups(plan.repins.count)) will be corrected and logged", systemImage: "pencil.circle")
                ForEach(plan.repins, id: \.groupID) { repin in
                    if let g = app.read({ try $0.group(repin.groupID) }) ?? nil {
                        Text("· Group at \(Format.dayAndTime.string(from: g.startedAt))")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            Text(plan.difference.summary).font(.footnote).foregroundStyle(.secondary)
        }
        .font(.subheadline)
    }
}
