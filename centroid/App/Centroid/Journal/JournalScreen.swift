import CentroidAppModel
import Photos
import PhotosUI
import SwiftUI

struct JournalScreen: View {
    @Environment(AppModel.self) private var app
    @State private var model: JournalModel
    @State private var path = NavigationPath()
    @State private var importItems: [PhotosPickerItem] = []
    @State private var importMessage: String?
    @State private var importing = false
    @State private var exporting = false

    init(app: AppModel) {
        _model = State(initialValue: JournalModel(app: app))
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $path) {
            List {
                ForEach(model.sections, id: \.title) { section in
                    Section(section.title) {
                        ForEach(section.entries) { entry in
                            NavigationLink(value: Route.session(entry.id)) {
                                JournalEntryRow(entry: entry)
                            }
                        }
                    }
                }
            }
            .themedBackground()
            .overlay {
                if model.entries.isEmpty {
                    ContentUnavailableView("No sessions yet", systemImage: "book.closed",
                                           description: Text("Scan a target or import photos to start your journal."))
                } else if model.filtered.isEmpty {
                    ContentUnavailableView.search(text: model.query)
                }
            }
            .overlay(alignment: .bottom) {
                if importing {
                    ProgressView("Importing…")
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .padding()
                }
            }
            .searchable(text: $model.query, prompt: "Firearm, setup, distance, ammunition, place")
            .navigationTitle("Journal")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    PhotosPicker(selection: $importItems, maxSelectionCount: 100, matching: .images, photoLibrary: .shared()) {
                        Label("Import photos", systemImage: "square.and.arrow.down")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { exporting = true } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                }
            }
            .routes()
            .sheet(isPresented: $exporting) { ExportSheet() }
            .alert("Import", isPresented: Binding(get: { importMessage != nil }, set: { if !$0 { importMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(importMessage ?? "")
            }
            .onChange(of: importItems) {
                guard !importItems.isEmpty else { return }
                let items = importItems
                importItems = []
                Task { await runImport(items) }
            }
            .task(id: app.changeCount) { model.refresh() }
        }
    }

    /// Imports a batch. The job ID comes from the selection, so picking the same photos
    /// again after an interruption resumes it instead of importing twice.
    private func runImport(_ items: [PhotosPickerItem]) async {
        importing = true
        defer { importing = false }
        var loaded: [(key: String, data: Data, taken: Date?)] = []
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            let key = item.itemIdentifier ?? "sha256:" + StableID.hash(data)
            loaded.append((key, data, PhotoFile.captureDate(of: data)))
        }
        guard !loaded.isEmpty else {
            importMessage = "Those photos couldn't be read."
            return
        }
        let job = StableID.uuid(from: loaded.map(\.key).sorted().joined(separator: "\n"))
        let batch = loaded.map { entry in
            BatchImportItem(sourceKey: entry.key, captureTimes: entry.taken.map { [$0] } ?? [], load: { entry.data })
        }
        guard let report = app.perform({ try $0.importBatch(jobID: job, items: batch) }) else { return }
        var lines = ["\(report.imported.count) photo\(report.imported.count == 1 ? "" : "s") added to Needs review."]
        if report.alreadyImported > 0 { lines.append("\(report.alreadyImported) were already imported.") }
        if !report.exactDuplicates.isEmpty { lines.append("\(report.exactDuplicates.count) match photos you already have. Both copies are kept for you to review.") }
        importMessage = lines.joined(separator: " ")
    }
}

struct JournalEntryRow: View {
    let entry: JournalEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(Format.day.string(from: entry.session.startedAt)).font(.headline)
                if let venue = entry.session.venue {
                    Text(venue).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(Format.groups(entry.groups.count)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            if !entry.groups.isEmpty {
                HStack(spacing: 4) {
                    ForEach(entry.groups.prefix(4)) { row in
                        MediaThumbnail(media: row.previewMediaID, maxPixel: 200)
                            .frame(width: 54, height: 54)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                    if entry.groups.count > 4 {
                        Text("+\(entry.groups.count - 4)").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            HStack(spacing: 4) {
                ForEach(entry.distanceBadges, id: \.self) { BadgeTag(text: $0, symbol: "ruler") }
                ForEach(entry.setupBadges, id: \.self) { BadgeTag(text: $0, symbol: "wrench.and.screwdriver") }
            }
            if !entry.fireBadges.isEmpty {
                HStack(spacing: 4) {
                    ForEach(entry.fireBadges, id: \.self) { BadgeTag(text: $0, symbol: "timer") }
                }
            }
            if entry.unresolvedPhotos > 0 {
                StatusBadge(status: StatusLabel(text: "\(entry.unresolvedPhotos) to review", symbol: "exclamationmark.circle", tone: .attention))
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

struct SessionDetailScreen: View {
    @Environment(AppModel.self) private var app
    let sessionID: SessionID
    @State private var entry: JournalEntry?
    @State private var editingNotes = false

    var body: some View {
        List {
            if let entry {
                Section {
                    ValueRow(label: "Started", value: Format.dayAndTime.string(from: entry.session.startedAt))
                    if let end = entry.session.endedAt { ValueRow(label: "Ended", value: Format.time.string(from: end)) }
                    else { Label("Open", systemImage: "circle.dotted").foregroundStyle(Theme.accent) }
                    if let venue = entry.session.venue { ValueRow(label: "Location", value: venue) }
                    ValueRow(label: "Photos", value: "\(entry.photoCount)")
                    if let notes = entry.session.notes { Text(notes).font(.footnote).foregroundStyle(.secondary) }
                }
                Section("Groups") {
                    ForEach(entry.groups) { row in
                        NavigationLink(value: Route.group(row.id)) { GroupRowView(row: row) }
                    }
                }
            }
        }
        .themedBackground()
        .navigationTitle(entry.map { Format.day.string(from: $0.session.startedAt) } ?? "Session")
        .task(id: app.changeCount) {
            let loaded: JournalEntry?? = app.read { (store: CentroidStore) -> JournalEntry? in
                guard let s = try store.session(sessionID) else { return nil }
                return try JournalModel.entry(s, store: store)
            }
            entry = loaded ?? nil
        }
    }
}

struct GroupRowView: View {
    let row: GroupRow

    var body: some View {
        HStack(spacing: 12) {
            MediaThumbnail(media: row.previewMediaID, maxPixel: 200)
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(row.firearmLabel).font(.subheadline.weight(.semibold))
                    Spacer()
                    if let score = row.score {
                        Text(score).font(.subheadline.weight(.semibold)).monospacedDigit()
                    }
                }
                Text(row.summary).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                HStack(spacing: 4) {
                    BadgeTag(text: row.distance, symbol: "ruler")
                    BadgeTag(text: row.setup.text, symbol: row.setup.symbol)
                }
                if let fire = row.fire { BadgeTag(text: fire, symbol: "timer") }
                StatusBadge(status: row.status)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// CSV export through the share sheet. Ordinary exports never include private details.
struct ExportSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var files: [URL] = []

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if files.isEmpty {
                        ProgressView()
                    } else {
                        ForEach(files, id: \.self) { url in
                            Label(url.lastPathComponent, systemImage: "tablecells")
                        }
                        ShareLink(items: files) {
                            Label("Share CSV files", systemImage: "square.and.arrow.up")
                        }
                    }
                } footer: {
                    Text("Groups, observations, usage and care, with stable IDs, units and timestamps. Serials, receipts, locations, notes and equipment photos are left out. Files you share can't be recalled later.")
                }
            }
            .navigationTitle("Export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Centroid export \(Format.isoDay.string(from: Date()))", isDirectory: true)
                try? FileManager.default.removeItem(at: folder)
                files = DataTransfer(app: app).exportCSV(into: folder) ?? []
            }
        }
        .presentationDetents([.medium, .large])
    }
}

extension Format {
    static let isoDay: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}
