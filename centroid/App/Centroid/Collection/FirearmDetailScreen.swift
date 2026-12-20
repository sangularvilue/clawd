import CentroidAppModel
import PhotosUI
import SwiftUI

/// Cover photo, name, current setup and counters, then Setup, History, Care, Photos and
/// Private Details. Every counter opens the records behind it.
struct FirearmDetailScreen: View {
    @Environment(AppModel.self) private var app
    @State private var model: FirearmDetailModel
    @State private var editing = false
    @State private var changingSetup = false
    @State private var loggingCare = false
    @State private var addingReminder = false
    @State private var settingEstimate = false
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var confirmArchive = false

    init(app: AppModel, firearm: Firearm) {
        _model = State(initialValue: FirearmDetailModel(app: app, firearm: firearm))
    }

    var body: some View {
        List {
            header
            counters
            setup
            careSection
            remindersSection
            photos
            PrivateDetailsSection(model: model)
            history
            archiveSection
        }
        .themedBackground()
        .navigationTitle(model.firearm.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button("Edit") { editing = true } }
        }
        .sheet(isPresented: $editing) { FirearmEditor(mode: .edit(model.firearm)) }
        .sheet(isPresented: $changingSetup) {
            let groups = app.read { try $0.groups(firearm: model.firearm.id) } ?? []
            SetupChangeSheet(draft: SetupDraft(firearm: model.firearm, revision: model.currentSetup),
                             lastGroup: groups.last, previousGroups: Array(groups.suffix(20).reversed()))
        }
        .sheet(isPresented: $loggingCare) { CareLogSheet(app: app, firearm: model.firearm) }
        .sheet(isPresented: $addingReminder) { ReminderEditor { model.addReminder($0) } }
        .sheet(isPresented: $settingEstimate) {
            PriorEstimateSheet(current: model.priorEstimate?.total) { model.setPriorEstimate($0, asOf: $1) }
        }
        .confirmationDialog("Archive \(model.firearm.displayName)?", isPresented: $confirmArchive, titleVisibility: .visible) {
            ForEach([ItemStatus.sold, .retired, .returned, .lost], id: \.self) { status in
                Button(status.rawValue.capitalized) { model.archive(status: status) }
            }
        } message: {
            Text("It leaves the gallery. Every session, score and setup recorded with it stays exactly as it was.")
        }
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            pickedPhoto = nil
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    model.addPhoto(data, caption: nil, makeCover: model.firearm.coverMediaID == nil)
                }
            }
        }
        .onDisappear { model.hidePrivate() }
        .task(id: app.changeCount) { model.refresh() }
    }

    private var header: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                if model.firearm.coverMediaID != nil {
                    MediaThumbnail(media: model.firearm.coverMediaID, maxPixel: 1000)
                        .frame(height: 200)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                Text(model.firearm.displayName).font(.title2.weight(.semibold))
                if !model.firearm.subtitle.isEmpty {
                    Text(model.firearm.subtitle).foregroundStyle(.secondary)
                }
                HStack {
                    if model.firearm.ownership != .owned {
                        BadgeTag(text: model.firearm.ownership.rawValue.capitalized, symbol: "person.2")
                    }
                    if model.firearm.archivedAt != nil {
                        BadgeTag(text: model.firearm.status.rawValue.capitalized, symbol: "archivebox")
                    }
                }
            }
            .listRowBackground(Color.clear)
        }
    }

    private var counters: some View {
        Section {
            ValueRow(label: "Current setup", value: model.currentSetup?.name ?? "Not recorded")
            NavigationLink {
                UsageList(title: "Recorded rounds", entries: model.usage.filter { $0.source != .priorEstimate })
            } label: {
                ValueRow(label: "Recorded rounds", value: model.recorded.recordedDescription)
            }
            NavigationLink {
                CareList(events: model.care)
            } label: {
                ValueRow(label: "Last cleaning", value: model.lastCleaningText)
            }
            NavigationLink {
                UsageList(title: "Since cleaning", entries: model.countedUsage)
            } label: {
                ValueRow(label: "Since cleaning", value: model.sinceCleaningText)
            }
            if let since = model.since, !since.needsOrdering.isEmpty {
                ForEach(model.usage.filter { since.needsOrdering.contains($0.id) }) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(entry.rounds.map { "\($0) rounds" } ?? "Use") on the day of the cleaning: before or after it?")
                            .font(.footnote)
                        HStack {
                            Button("Before") { model.answer(entry.id, cameAfterCleaning: false) }
                            Button("After") { model.answer(entry.id, cameAfterCleaning: true) }
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            Button {
                settingEstimate = true
            } label: {
                ValueRow(label: "Before records", value: model.priorEstimate.map { "about \($0.total) (estimate)" } ?? "Add an estimate")
            }
            .foregroundStyle(.primary)
        } footer: {
            Text("Recorded rounds count only what is in this journal. Any estimate of earlier use is shown apart from it.")
        }
    }

    private var setup: some View {
        Section("Setup") {
            if let s = model.currentSetup {
                ForEach(Array(s.items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline) {
                        Text(item.slot.displayName).foregroundStyle(.secondary)
                        Spacer()
                        VStack(alignment: .trailing) {
                            Text(item.label)
                            Text(item.state.displayName).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .font(.subheadline)
                }
                Text("Since \(Format.dayAndTime.string(from: s.effectiveAt))").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("No setup recorded. Groups shot now are marked “Setup unknown”.").foregroundStyle(.secondary)
            }
            Button { changingSetup = true } label: { Label("Change setup…", systemImage: "wrench.and.screwdriver") }
        }
    }

    private var careSection: some View {
        Section("Care") {
            ForEach(model.care.prefix(5)) { e in
                CareRow(event: e)
            }
            Button { loggingCare = true } label: { Label("Log care", systemImage: "sparkles") }
        }
    }

    private var remindersSection: some View {
        Section("Reminders") {
            ForEach(model.reminders) { r in
                VStack(alignment: .leading, spacing: 6) {
                    Text(r.title).font(.subheadline.weight(.semibold))
                    Text("\(r.basisDescription(sinceCleaning: model.since)) · \(stateText(r.state))").font(.caption).foregroundStyle(.secondary)
                    if !isCompleted(r.state) {
                        HStack {
                            Button("Done") { model.complete(r) }
                            Button("Snooze a week") { model.snooze(r, days: 7) }
                            Button("Dismiss") { model.acknowledge(r) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
            Button { addingReminder = true } label: { Label("Add reminder", systemImage: "bell.badge") }
        }
    }

    private var photos: some View {
        Section("Photos") {
            if !model.photos.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.photos, id: \.self) { media in
                            MediaThumbnail(media: media, maxPixel: 400)
                                .frame(width: 96, height: 96)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(alignment: .topTrailing) {
                                    if model.firearm.coverMediaID == media {
                                        Image(systemName: "star.fill").padding(4).foregroundStyle(Theme.accent)
                                            .accessibilityLabel("Cover photo")
                                    }
                                }
                                .contextMenu {
                                    Button("Use as cover") { model.setCover(media) }
                                }
                        }
                    }
                }
            }
            PhotosPicker(selection: $pickedPhoto, matching: .images) {
                Label("Add photo", systemImage: "photo.badge.plus")
            }
        }
    }

    private var history: some View {
        Section("History") {
            if model.timeline.isEmpty { Text("Nothing recorded yet").foregroundStyle(.secondary) }
            ForEach(model.timeline.prefix(30)) { item in
                TimelineRow(item: item)
            }
        }
    }

    private var archiveSection: some View {
        Section {
            if model.firearm.archivedAt == nil {
                Button("Archive…") { confirmArchive = true }
            } else {
                Button("Restore to collection") { model.restoreFromArchive() }
            }
        }
    }

    private func isCompleted(_ s: ReminderState) -> Bool {
        if case .completed = s { return true }
        return false
    }

    private func stateText(_ s: ReminderState) -> String {
        switch s {
        case .active: "Active"
        case .acknowledged: "Dismissed"
        case .snoozed(let until): "Snoozed until \(Format.day.string(from: until))"
        case .completed(_, let at): "Done \(Format.day.string(from: at))"
        }
    }
}

struct TimelineRow: View {
    let item: TimelineItem

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: item.symbol).foregroundStyle(Theme.accent).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.subheadline)
                if let detail = item.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                Text(Format.day.string(from: item.date)).font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct CareRow: View {
    let event: CareEvent

    var body: some View {
        let kind = Format.careKind(event.kind)
        VStack(alignment: .leading, spacing: 2) {
            Label(kind.title, systemImage: kind.symbol).font(.subheadline)
            Text([Format.day.string(from: event.performed.instant), scopeText, event.provider].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
            if let notes = event.notes { Text(notes).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private var scopeText: String? {
        switch event.scope {
        case .firearm: nil
        case .partial: "Partial"
        case .accessoriesOnly: "Accessories only"
        }
    }
}

struct CareList: View {
    let events: [CareEvent]

    var body: some View {
        List {
            if events.isEmpty { Text("No care recorded").foregroundStyle(.secondary) }
            ForEach(events) { CareRow(event: $0) }
        }
        .themedBackground()
        .navigationTitle("Care")
    }
}

struct UsageList: View {
    let title: String
    let entries: [UsageEntry]

    var body: some View {
        List {
            if entries.isEmpty { Text("Nothing recorded").foregroundStyle(.secondary) }
            ForEach(entries.sorted { $0.time.instant > $1.time.instant }) { e in
                HStack {
                    VStack(alignment: .leading) {
                        Text(source(e.source)).font(.subheadline)
                        Text(Format.dayAndTime.string(from: e.time.instant)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(e.rounds.map { "\($0)\(e.quality == .estimated ? " (est.)" : "")" } ?? "Unknown")
                        .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
            }
        }
        .themedBackground()
        .navigationTitle(title)
    }

    private func source(_ s: UsageSource) -> String {
        switch s {
        case .group: "Group"
        case .unscored: "Unscored"
        case .sessionResidual: "Session remainder"
        case .priorEstimate: "Before records"
        }
    }
}

struct PriorEstimateSheet: View {
    @Environment(\.dismiss) private var dismiss
    let save: (Int, Date) -> Void
    @State private var rounds: Int?
    @State private var asOf = Date()

    init(current: Int?, save: @escaping (Int, Date) -> Void) {
        self.save = save
        _rounds = State(initialValue: current)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    OptionalNumberField(title: "Rounds (estimate)", value: $rounds)
                    DatePicker("As of", selection: $asOf, displayedComponents: .date)
                } footer: {
                    Text("For a firearm with use before this journal. It stays separate from recorded rounds and is never added to them.")
                }
            }
            .navigationTitle("Earlier use")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let rounds { save(rounds, asOf) }
                        dismiss()
                    }
                    .disabled(rounds == nil)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
