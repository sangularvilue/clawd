import CentroidAppModel
import SwiftUI

struct CollectionScreen: View {
    @Environment(AppModel.self) private var app
    @State private var model: CollectionModel
    @State private var path = NavigationPath()
    @State private var showingAccessories = false
    @State private var addingFirearm = false
    @State private var addingAccessory = false
    @State private var showingSettings = false

    init(app: AppModel) {
        _model = State(initialValue: CollectionModel(app: app))
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("Show", selection: $showingAccessories) {
                        Text("Firearms").tag(false)
                        Text("Accessories").tag(true)
                    }
                    .pickerStyle(.segmented)
                    if showingAccessories {
                        accessories
                    } else {
                        gallery
                    }
                    Toggle("Show archived", isOn: $model.showArchived)
                        .font(.footnote)
                        .padding(.top, 8)
                }
                .padding()
            }
            .background(Theme.canvas)
            .navigationTitle("Collection")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showingSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { addingFirearm = true } label: { Label("Firearm", systemImage: "scope") }
                        Button { addingAccessory = true } label: { Label("Accessory", systemImage: "puzzlepiece.extension") }
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                }
            }
            .routes()
            .sheet(isPresented: $addingFirearm) { FirearmEditor(mode: .add) }
            .sheet(isPresented: $addingAccessory) { AccessoryEditor(accessory: nil) }
            .sheet(isPresented: $showingSettings) { SettingsScreen() }
            .task(id: app.changeCount) { model.refresh() }
            .onChange(of: model.showArchived) { model.refresh() }
        }
    }

    @ViewBuilder
    private var gallery: some View {
        if model.cards.isEmpty {
            ContentUnavailableView {
                Label("No firearms", systemImage: "scope")
            } description: {
                Text("Only a name is needed. Serial numbers and photos are optional.")
            } actions: {
                Button("Add a firearm") { addingFirearm = true }.buttonStyle(.borderedProminent)
            }
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 12)], spacing: 12) {
                ForEach(model.cards) { card in
                    NavigationLink(value: Route.firearm(card.id)) {
                        FirearmCardView(card: card)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var accessories: some View {
        if model.accessories.isEmpty {
            ContentUnavailableView {
                Label("No accessories", systemImage: "puzzlepiece.extension")
            } description: {
                Text("Track optics, grips and other parts that move between firearms. Two identical items can be kept apart by label.")
            } actions: {
                Button("Add an accessory") { addingAccessory = true }.buttonStyle(.borderedProminent)
            }
        } else {
            VStack(spacing: 8) {
                ForEach(model.accessories) { row in
                    NavigationLink(value: Route.accessory(row.id)) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.accessory.label).font(.headline)
                                Text([row.accessory.category, row.accessory.manufacturer, row.accessory.model].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                                Label(row.fittedTo.map { "On \($0)" } ?? "Not fitted", systemImage: row.fittedTo == nil ? "tray" : "link")
                                    .font(.caption)
                            }
                            Spacer()
                            if row.accessory.archivedAt != nil { BadgeTag(text: "Archived", symbol: "archivebox") }
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

struct FirearmCardView: View {
    let card: FirearmCard

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MediaThumbnail(media: card.firearm.coverMediaID, maxPixel: 500)
                .frame(height: 110)
                .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 4) {
                Text(card.firearm.displayName).font(.headline).lineLimit(1)
                if !card.subtitle.isEmpty {
                    Text(card.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if let setup = card.setupName {
                    Label(setup, systemImage: "wrench.and.screwdriver").font(.caption).lineLimit(1)
                }
                Text(card.recorded).font(.caption).monospacedDigit()
                Text(card.sinceCleaning).font(.caption2).foregroundStyle(.secondary).monospacedDigit().lineLimit(2)
                if card.firearm.archivedAt != nil {
                    BadgeTag(text: card.firearm.status.rawValue.capitalized, symbol: "archivebox")
                } else if card.firearm.ownership != .owned {
                    BadgeTag(text: card.firearm.ownership.rawValue.capitalized, symbol: "person.2")
                }
            }
            .padding(10)
        }
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}

struct AccessoryDetailScreen: View {
    @Environment(AppModel.self) private var app
    let accessoryID: AccessoryID
    @State private var editing = false
    @State private var intervals: [InstallationInterval] = []
    @State private var care: [CareEvent] = []

    var body: some View {
        List {
            if let a = app.accessory(accessoryID) {
                Section {
                    ValueRow(label: "Category", value: a.category)
                    if let m = a.manufacturer { ValueRow(label: "Manufacturer", value: m) }
                    if let m = a.model { ValueRow(label: "Model", value: m) }
                    ValueRow(label: "Status", value: a.status.rawValue.capitalized)
                    if let notes = a.notes { Text(notes).font(.footnote).foregroundStyle(.secondary) }
                }
                Section("Fitted") {
                    if intervals.isEmpty { Text("Never fitted").foregroundStyle(.secondary) }
                    ForEach(Array(intervals.reversed().enumerated()), id: \.offset) { _, i in
                        VStack(alignment: .leading) {
                            Text(app.firearm(i.firearmID)?.displayName ?? "Removed firearm").font(.subheadline)
                            Text("\(Format.day.string(from: i.start)) – \(i.end.map { Format.day.string(from: $0) } ?? "now")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("Care") {
                    if care.isEmpty { Text("No care recorded").foregroundStyle(.secondary) }
                    ForEach(care) { e in
                        Label("\(Format.careKind(e.kind).title) · \(Format.day.string(from: e.performed.instant))", systemImage: Format.careKind(e.kind).symbol)
                    }
                }
                Section {
                    if a.archivedAt == nil {
                        Button("Archive") {
                            var copy = a
                            copy.archivedAt = app.now
                            copy.status = .retired
                            app.perform { try $0.updateAccessory(copy) }
                        }
                    } else {
                        Button("Restore") {
                            var copy = a
                            copy.archivedAt = nil
                            copy.status = .active
                            app.perform { try $0.updateAccessory(copy) }
                        }
                    }
                } footer: {
                    Text("Archived items leave the gallery. Every result recorded with them stays as it was.")
                }
            }
        }
        .themedBackground()
        .navigationTitle(app.accessory(accessoryID)?.label ?? "Accessory")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button("Edit") { editing = true } }
        }
        .sheet(isPresented: $editing) { AccessoryEditor(accessory: app.accessory(accessoryID)) }
        .task(id: app.changeCount) {
            let histories = app.read { try $0.allSetupHistories() } ?? []
            intervals = Installations.intervals(for: accessoryID, in: histories)
            care = app.read { try $0.careEvents(accessory: accessoryID) } ?? []
        }
    }
}
