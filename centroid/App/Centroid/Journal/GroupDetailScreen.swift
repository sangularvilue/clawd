import CentroidAppModel
import SwiftUI
import UIKit

/// One group's scorecard: always shown with the setup pinned when it was shot.
struct GroupDetailScreen: View {
    @Environment(AppModel.self) private var app
    @State private var model: GroupDetailModel
    @State private var editingDistance = false
    @State private var editingDetails = false
    @State private var editingFire = false

    init(app: AppModel, groupID: GroupID) {
        _model = State(initialValue: GroupDetailModel(app: app, groupID: groupID))
    }

    var body: some View {
        List {
            if let card = model.card {
                Section {
                    AnnotatedPhoto(card: card, captures: model.captures)
                        .listRowInsets(EdgeInsets())
                }

                Section("Result") {
                    ForEach(model.metricRows, id: \.label) { row in
                        ValueRow(label: row.label, value: row.value)
                    }
                    if card.score != nil, let analysis = card.analysis {
                        Text("Calculated with \(analysis.targetCode ?? "target") and rule \(analysis.ruleID ?? "—"). An estimate, not an official score.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section("Recorded with") {
                    firearmRow(card)
                    setupRow(card)
                    Button { editingDistance = true } label: {
                        ValueRow(label: "Distance", value: Format.distance(card.group.distance))
                    }
                    .foregroundStyle(.primary)
                    Button { editingFire = true } label: {
                        ValueRow(label: "Course of fire", value: Format.fire(card.group.fireType, limit: card.group.timeLimit) ?? "Not recorded")
                    }
                    .foregroundStyle(.primary)
                    Button { editingDetails = true } label: {
                        ValueRow(label: "Ammunition", value: card.group.ammunition ?? "Not recorded")
                    }
                    .foregroundStyle(.primary)
                    if card.group.firearmID != nil {
                        RoundsEditor(current: model.rounds) { model.setRounds($0) }
                    }
                    if let notes = card.group.notes { Text(notes).font(.footnote).foregroundStyle(.secondary) }
                }

                if !model.numberedMarks.isEmpty {
                    Section("Marks") {
                        ForEach(model.numberedMarks, id: \.number) { item in
                            Text(item.label).font(.footnote).monospacedDigit()
                        }
                    }
                }

                Section("Photos") {
                    ForEach(model.captures) { capture in
                        NavigationLink(value: Route.marking(card.group.id, capture.id)) {
                            HStack {
                                MediaThumbnail(media: capture.mediaID, maxPixel: 160)
                                    .frame(width: 44, height: 44)
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                                VStack(alignment: .leading) {
                                    Text(card.analysis == nil ? "Mark shots" : "Correct marks")
                                    Text(capture.capturedAt.map { "Taken \(Format.dayAndTime.string(from: $0))" } ?? "Imported \(Format.dayAndTime.string(from: capture.importedAt))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                if !model.history.isEmpty {
                    Section("History") {
                        ForEach(model.history) { event in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(event.field): \(event.before ?? "—") → \(event.after ?? "—")")
                                    .font(.caption).lineLimit(2)
                                Text(Format.dayAndTime.string(from: event.at)).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .themedBackground()
        .navigationTitle(model.card.map { Format.dayAndTime.string(from: $0.group.startedAt) } ?? "Group")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $editingDistance) {
            if let g = model.group {
                DistanceSheet(initial: g.distance) { model.setDistance($0) }
            }
        }
        .sheet(isPresented: $editingFire) {
            if let g = model.group {
                FireSheet(group: g, choices: app.fireTypeChoices) { model.setFire($0, timeLimit: $1) }
            }
        }
        .sheet(isPresented: $editingDetails) {
            if let g = model.group {
                GroupDetailsSheet(group: g) { ammo, shots, notes in
                    model.updateDetails(ammunition: ammo, expectedShots: shots, notes: notes)
                }
            }
        }
        .task(id: app.changeCount) { model.refresh() }
    }

    @ViewBuilder
    private func firearmRow(_ card: Scorecard) -> some View {
        if card.group.firearmID == nil {
            Menu {
                ForEach(app.firearms) { f in
                    Button(f.displayName) { model.assign(f.id) }
                }
            } label: {
                ValueRow(label: "Firearm", value: "Unassigned · choose")
            }
            .disabled(app.firearms.isEmpty)
        } else {
            ValueRow(label: "Firearm", value: card.firearmLabel ?? "—")
        }
    }

    @ViewBuilder
    private func setupRow(_ card: Scorecard) -> some View {
        let status = Format.setup(card.group.setup, revision: card.setup)
        Menu {
            Section("Correct the setup for this group only") {
                ForEach(model.revisions.reversed()) { r in
                    Button("\(r.name) · from \(Format.day.string(from: r.effectiveAt))") { model.correctSetup(to: .revision(r.id)) }
                }
                Button("Unknown") { model.correctSetup(to: .unknown) }
                Button("Mixed") { model.correctSetup(to: .mixed) }
            }
        } label: {
            HStack {
                Text("Setup").foregroundStyle(.primary)
                Spacer()
                StatusBadge(status: status)
            }
        }
        .disabled(card.group.firearmID == nil)
        if let setup = card.setup {
            Text(setup.items.map { "\($0.slot.displayName): \($0.label)" }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
        }
        if model.lastCorrection != nil {
            Button {
                model.undoLastCorrection()
            } label: {
                Label("Undo setup correction", systemImage: "arrow.uturn.backward")
            }
        }
    }
}

/// The photo with the accepted marks, numbered as when they were placed.
struct AnnotatedPhoto: View {
    @Environment(AppModel.self) private var app
    let card: Scorecard
    let captures: [Capture]
    @State private var image: UIImage?
    @State private var size: PixelSize?
    @State private var original: Data?

    private var capture: Capture? {
        captures.first { $0.id == card.analysis?.captureID } ?? captures.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let image, let size {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .overlay {
                        GeometryReader { geo in
                            let k = geo.size.width / size.width
                            ForEach(Array(hits.enumerated()), id: \.offset) { i, o in
                                if let p = o.image {
                                    Circle()
                                        .stroke(Theme.mark, lineWidth: 2)
                                        .frame(width: 18, height: 18)
                                        .overlay(Text("\(i + 1)").font(.system(size: 9, weight: .bold)).foregroundStyle(.white).offset(y: -14))
                                        .position(x: p.x * k, y: p.y * k)
                                }
                            }
                        }
                    }
                    .accessibilityLabel("Target photo with \(hits.count) marks")
            } else {
                Rectangle().fill(Theme.card).frame(height: 240).overlay(ProgressView())
            }
            if let original {
                ShareLink(item: SharedPhoto(original: original), preview: SharePreview("Target photo")) {
                    Label("Share photo", systemImage: "square.and.arrow.up")
                }
                .padding(.horizontal)
                Text("Shared copies leave out location and camera details, but the picture itself may still show identifying information.")
                    .font(.caption2).foregroundStyle(.secondary)
                    .padding([.horizontal, .bottom])
            }
        }
        .task(id: capture?.id) { await load() }
    }

    private var hits: [ShotObservation] {
        guard card.analysis?.captureID == capture?.id else { return [] }
        return card.observations.filter { $0.kind == .hit }
    }

    private func load() async {
        guard let capture, let data = try? app.store.originalData(of: capture.id) else { return }
        let decoded = await Task.detached(priority: .userInitiated) {
            (PhotoFile.downsample(data, maxPixel: 1600), PhotoFile.uprightSize(of: data))
        }.value
        image = decoded.0
        size = decoded.1
        original = data
    }
}

struct RoundsEditor: View {
    let current: UsageEntry?
    let save: (Int?) -> Void
    @State private var rounds: Int?

    var body: some View {
        HStack {
            Text("Rounds")
            Spacer()
            OptionalNumberField(title: "Not recorded", value: $rounds)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 110)
                .onSubmit { save(rounds) }
            if rounds != current?.rounds {
                Button("Save") { save(rounds) }.buttonStyle(.borderless)
            }
        }
        .onAppear { rounds = current?.rounds }
        .onChange(of: current?.rounds) { _, value in rounds = value }
    }
}

struct DistanceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var distance: ShootingDistance?
    let save: (ShootingDistance?) -> Void

    init(initial: ShootingDistance?, save: @escaping (ShootingDistance?) -> Void) {
        _distance = State(initialValue: initial)
        self.save = save
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DistanceField(distance: $distance)
                } footer: {
                    Text("10 yards and 10 meters are kept apart. Leave empty if unknown.")
                }
            }
            .navigationTitle("Distance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save(distance); dismiss() } }
            }
        }
        .presentationDetents([.medium])
    }
}

/// Tags one group with its course of fire. Not equipment history, so the setup is untouched.
struct FireSheet: View {
    @Environment(\.dismiss) private var dismiss
    let choices: [FireType]
    let save: (FireType?, TimeInterval?) -> Void
    @State private var fireType: FireType?
    @State private var timeLimit: TimeInterval?

    init(group: ShotGroup, choices: [FireType], save: @escaping (FireType?, TimeInterval?) -> Void) {
        self.choices = choices
        self.save = save
        _fireType = State(initialValue: group.fireType)
        _timeLimit = State(initialValue: group.timeLimit)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    FireTypeFields(fireType: $fireType, timeLimit: $timeLimit, choices: choices)
                } footer: {
                    Text("Used to find and compare groups. Nothing is scored against it.")
                }
            }
            .navigationTitle("Course of fire")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save(fireType, timeLimit); dismiss() } }
            }
        }
        .presentationDetents([.medium])
    }
}

struct GroupDetailsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let save: (String?, Int?, String?) -> Void
    @State private var ammunition: String
    @State private var shots: Int?
    @State private var notes: String

    init(group: ShotGroup, save: @escaping (String?, Int?, String?) -> Void) {
        self.save = save
        _ammunition = State(initialValue: group.ammunition ?? "")
        _shots = State(initialValue: group.expectedShots)
        _notes = State(initialValue: group.notes ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Ammunition", text: $ammunition)
                OptionalNumberField(title: "Shots fired (optional)", value: $shots)
                TextField("Notes", text: $notes, axis: .vertical)
            }
            .navigationTitle("Group details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save(ammunition, shots, notes)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
