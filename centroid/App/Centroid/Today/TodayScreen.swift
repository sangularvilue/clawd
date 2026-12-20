import CentroidAppModel
import SwiftUI

struct TodayScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(SessionFlow.self) private var flow
    @Environment(Navigator.self) private var navigator
    @State private var model: TodayModel
    @State private var path = NavigationPath()
    @State private var addingFirearm = false
    @State private var careFor: Firearm?
    @State private var showingSettings = false

    init(app: AppModel) {
        _model = State(initialValue: TodayModel(app: app))
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if model.isEmpty {
                    FirstUseView(
                        scan: { navigator.tab = .scan },
                        addFirearm: { addingFirearm = true }
                    )
                } else {
                    content
                }
            }
            .navigationTitle("Today")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingSettings = true } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                }
            }
            .routes()
            .sheet(isPresented: $addingFirearm) { FirearmEditor(mode: .add) }
            .sheet(item: $careFor) { CareLogSheet(app: app, firearm: $0) }
            .sheet(isPresented: $showingSettings) { SettingsScreen() }
            .task(id: app.changeCount) { model.refresh() }
        }
    }

    private var content: some View {
        List {
            Section {
                if let session = app.openSession {
                    Button {
                        flow.resume(session)
                        navigator.tab = .scan
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("Resume session", systemImage: "play.circle.fill").font(.headline)
                            Text("Started \(Format.dayAndTime.string(from: session.startedAt))\(session.venue.map { " · \($0)" } ?? "")")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Button {
                        navigator.tab = .scan
                    } label: {
                        Label("Start a session", systemImage: "camera.viewfinder").font(.headline)
                    }
                }
            }

            if !model.review.isEmpty {
                Section {
                    ForEach(model.review) { item in
                        ReviewRow(item: item) { openReview(item) }
                    }
                } header: {
                    Text("Needs review · \(model.review.count)")
                } footer: {
                    Text("Photos are saved. Review them whenever you like.")
                }
            }

            Section("Care") {
                ForEach(model.upcoming, id: \.reminder.id) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Label(entry.reminder.title, systemImage: "bell")
                            .font(.subheadline.weight(.semibold))
                        Text([entry.firearm?.displayName, entry.basis].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        if let firearm = entry.firearm {
                            Button("Log care") { careFor = firearm }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.borderless)
                        }
                    }
                    .padding(.vertical, 2)
                }
                if !app.firearms.isEmpty {
                    Menu {
                        ForEach(app.firearms) { f in
                            Button(f.displayName) { careFor = f }
                        }
                    } label: {
                        Label("Log care", systemImage: "sparkles")
                    }
                }
                if model.upcoming.isEmpty && app.firearms.isEmpty {
                    Text("Add a firearm to track cleaning and reminders.").foregroundStyle(.secondary)
                }
            }

            if !model.recent.isEmpty {
                Section("Recent") {
                    ForEach(model.recent) { entry in
                        NavigationLink(value: Route.session(entry.id)) {
                            JournalEntryRow(entry: entry)
                        }
                    }
                }
            }
        }
        .themedBackground()
    }

    private func openReview(_ item: ReviewItem) {
        guard let group = item.group ?? app.groupForReview(item.capture) else { return }
        path.append(Route.marking(group.id, item.capture.id))
    }
}

struct ReviewRow: View {
    let item: ReviewItem
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                MediaThumbnail(media: item.capture.mediaID, maxPixel: 160)
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(Format.dayAndTime.string(from: item.date)).font(.caption).foregroundStyle(.secondary)
                    StatusBadge(status: item.status)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .accessibilityHint("Opens the photo to mark shots")
    }
}

/// The empty library: two ways in, no account, nothing required.
struct FirstUseView: View {
    let scan: () -> Void
    let addFirearm: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                Image(systemName: "scope")
                    .font(.system(size: 64, weight: .ultraLight))
                    .foregroundStyle(Theme.accent)
                    .padding(.top, 48)
                    .accessibilityHidden(true)
                VStack(spacing: 10) {
                    Text("Your targets, kept").font(.largeTitle.weight(.semibold))
                    Text("Photograph a target and Centroid keeps the original, the score, the distance and the exact equipment you used. Everything stays on this iPhone. No account needed.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
                VStack(spacing: 12) {
                    Button(action: scan) {
                        Label("Scan a target", systemImage: "camera.viewfinder")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    Button(action: addFirearm) {
                        Label("Add a firearm", systemImage: "plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
                Text("A target without a firearm is fine. You can organize it later.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                TemplateShareLinks()
            }
            .padding(24)
        }
        .background(Theme.canvas)
    }
}
