import CentroidAppModel
import SwiftUI

/// Closing a session: rounds by firearm, unscored use, photos still to review and
/// optional expenses. Nothing here is required to close.
struct SessionCloseSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(SessionFlow.self) private var flow
    @Environment(\.dismiss) private var dismiss
    @State private var summary: SessionCloseSummary?

    var body: some View {
        NavigationStack {
            Form {
                if let summary {
                    ForEach(summary.firearms) { entry in
                        FirearmRoundsSection(entry: entry) { self.summary = flow.closeSummary() }
                    }
                    if !summary.unassignedGroups.isEmpty {
                        Section {
                            Label("\(Format.groups(summary.unassignedGroups.count)) without a firearm", systemImage: "questionmark.circle")
                        } footer: {
                            Text("Assign them later from the journal. Their rounds are counted once a firearm is set.")
                        }
                    }
                    UnscoredSection { self.summary = flow.closeSummary() }
                    Section {
                        if summary.unresolvedCaptures.isEmpty {
                            Label("Every photo is reviewed", systemImage: "checkmark.circle").foregroundStyle(Theme.good)
                        } else {
                            Label("\(summary.unresolvedCaptures.count) photo\(summary.unresolvedCaptures.count == 1 ? "" : "s") still to review", systemImage: "clock")
                        }
                    } header: {
                        Text("Photos")
                    } footer: {
                        Text("Unreviewed photos stay in Today under Needs review. Closing doesn't change them.")
                    }
                    ExpenseSection()
                }
            }
            .themedBackground()
            .navigationTitle("End session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Not yet") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close session") {
                        flow.close()
                        dismiss()
                    }
                }
            }
            .onAppear { summary = flow.closeSummary() }
        }
    }
}

private struct FirearmRoundsSection: View {
    @Environment(SessionFlow.self) private var flow
    let entry: SessionFirearmSummary
    let changed: () -> Void
    @State private var statedTotal: Int?
    @State private var result: Reconciliation?

    var body: some View {
        Section {
            ValueRow(label: "Recorded this session", value: entry.recorded.recordedDescription)
            ForEach(entry.groupsWithoutRounds) { g in
                GroupRoundsRow(group: g, changed: changed)
            }
            if entry.groupsWithoutRounds.contains(where: { $0.expectedShots != nil }) {
                Button("Use the shot counts for groups without rounds") {
                    flow.fillRoundsFromShotCounts(for: entry.id)
                    changed()
                }
            }
            HStack {
                Text("Total fired")
                OptionalNumberField(title: "Optional", value: $statedTotal)
                    .multilineTextAlignment(.trailing)
            }
            if let statedTotal {
                Button("Compare with recorded") { result = flow.reconcile(firearm: entry.id, statedTotal: statedTotal) }
            }
            if let result {
                switch result {
                case .balanced:
                    Label("Matches the recorded rounds", systemImage: "checkmark.circle").foregroundStyle(Theme.good)
                case .residual(let n, let hasUnknown):
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(n) more than recorded\(hasUnknown ? ", and some groups have no count" : "").")
                        Button("Record \(n) unscored rounds") {
                            flow.confirmResidual(firearm: entry.id, rounds: n)
                            self.result = nil
                            changed()
                        }
                        .buttonStyle(.bordered)
                    }
                case .totalBelowEntries(let by):
                    Label("\(by) fewer than recorded. Check the group counts; nothing was changed.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.accent)
                }
            }
        } header: {
            Text(entry.firearm.displayName)
        }
    }
}

private struct GroupRoundsRow: View {
    @Environment(SessionFlow.self) private var flow
    let group: ShotGroup
    let changed: () -> Void
    @State private var rounds: Int?

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("Group at \(Format.time.string(from: group.startedAt))")
                Text(Format.distance(group.distance)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            OptionalNumberField(title: "Rounds", value: $rounds)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 90)
                .onSubmit(save)
            Button("Save", action: save).disabled(rounds == nil).buttonStyle(.borderless)
        }
        .onAppear { rounds = group.expectedShots }
    }

    private func save() {
        guard let rounds else { return }
        flow.setRounds(group, rounds)
        changed()
    }
}

private struct UnscoredSection: View {
    @Environment(AppModel.self) private var app
    @Environment(SessionFlow.self) private var flow
    let changed: () -> Void
    @State private var firearm: FirearmID?
    @State private var rounds: Int?
    @State private var estimated = false

    var body: some View {
        if !app.firearms.isEmpty {
            Section {
                Picker("Firearm", selection: $firearm) {
                    Text("Choose").tag(FirearmID?.none)
                    ForEach(app.firearms) { f in Text(f.displayName).tag(Optional(f.id)) }
                }
                HStack {
                    Text("Rounds")
                    OptionalNumberField(title: "Count", value: $rounds).multilineTextAlignment(.trailing)
                }
                Toggle("Estimated", isOn: $estimated)
                Button("Add unscored use") {
                    guard let firearm, let rounds else { return }
                    flow.addUnscored(firearm: firearm, rounds: rounds, quality: estimated ? .estimated : .exact)
                    self.rounds = nil
                    changed()
                }
                .disabled(firearm == nil || rounds == nil)
            } header: {
                Text("Unscored use")
            } footer: {
                Text("Rounds fired without a target, such as drills or function checks.")
            }
        }
    }
}

private struct ExpenseSection: View {
    @Environment(SessionFlow.self) private var flow
    @State private var amount: Money?
    @State private var category = "range fee"
    @State private var added: [String] = []

    var body: some View {
        Section {
            Picker("Category", selection: $category) {
                ForEach(["range fee", "ammunition", "targets", "other"], id: \.self) { Text($0.capitalized).tag($0) }
            }
            MoneyField(title: "Amount", money: $amount)
            Button("Add expense") {
                guard let amount else { return }
                flow.addExpense(amount, category: category)
                added.append("\(category.capitalized) · \(Format.money(amount))")
                self.amount = nil
            }
            .disabled(amount == nil)
            ForEach(added, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("Expenses (optional)")
        }
    }
}
