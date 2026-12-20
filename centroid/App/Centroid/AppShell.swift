import CentroidAppModel
import SwiftUI

enum AppTab: Hashable {
    case today, journal, scan, analytics, collection
}

/// Screens reachable from more than one tab.
enum Route: Hashable {
    case session(SessionID)
    case group(GroupID)
    case marking(GroupID, CaptureID)
    case firearm(FirearmID)
    case accessory(AccessoryID)
}

/// Shared tab selection, so Today can send the user to Scan.
@MainActor
@Observable
final class Navigator {
    var tab: AppTab = .today
}

struct AppShell: View {
    let app: AppModel
    @State private var flow: SessionFlow
    @State private var lock: PrivacyLock
    @State private var navigator = Navigator()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(SettingsKey.appearance) private var appearance = Appearance.dark
    @AppStorage(SettingsKey.lockEnabled) private var lockEnabled = false
    @AppStorage(SettingsKey.lockTimeout) private var lockTimeout = 60.0

    init(app: AppModel) {
        self.app = app
        _flow = State(initialValue: SessionFlow(app: app))
        let defaults = UserDefaults.standard
        let timeout = defaults.object(forKey: SettingsKey.lockTimeout) as? Double ?? 60
        _lock = State(initialValue: PrivacyLock(isEnabled: defaults.bool(forKey: SettingsKey.lockEnabled), timeout: timeout))
    }

    var body: some View {
        @Bindable var navigator = navigator
        TabView(selection: $navigator.tab) {
            TodayScreen(app: app)
                .tabItem { Label("Today", systemImage: "sun.horizon") }
                .tag(AppTab.today)
            JournalScreen(app: app)
                .tabItem { Label("Journal", systemImage: "book.closed") }
                .tag(AppTab.journal)
            ScanScreen()
                .tabItem { Label("Scan", systemImage: "camera.viewfinder") }
                .tag(AppTab.scan)
            AnalyticsScreen(app: app)
                .tabItem { Label("Analytics", systemImage: "chart.xyaxis.line") }
                .tag(AppTab.analytics)
            CollectionScreen(app: app)
                .tabItem { Label("Collection", systemImage: "square.grid.2x2") }
                .tag(AppTab.collection)
        }
        .environment(app)
        .environment(flow)
        .environment(lock)
        .environment(navigator)
        .tint(Theme.accent)
        .preferredColorScheme(appearance.colorScheme)
        .overlay {
            if lock.isLocked || lock.isObscured {
                PrivacyCover(lock: lock, isActive: scenePhase == .active)
            }
        }
        .onChange(of: scenePhase) { _, phase in lock.scene(phase.value) }
        .onChange(of: lockEnabled) { _, on in lock.setEnabled(on) }
        .onChange(of: lockTimeout) { _, seconds in lock.timeout = seconds }
        .alert("Not saved", isPresented: Binding(
            get: { app.errorMessage != nil },
            set: { if !$0 { app.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(app.errorMessage ?? "")
        }
        .task(id: app.changeCount) {
            await ReminderNotifications.sync(app)
        }
    }
}

/// Covers the journal when locked, and in the app switcher.
struct PrivacyCover: View {
    let lock: PrivacyLock
    let isActive: Bool

    var body: some View {
        ZStack {
            Theme.canvas.ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "scope")
                    .font(.system(size: 48, weight: .light))
                    .foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
                Text("Centroid").font(.title2.weight(.semibold))
                if lock.isLocked {
                    Button {
                        Task { await lock.unlock(with: DeviceAuthenticator()) }
                    } label: {
                        Label("Unlock", systemImage: "faceid")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .task(id: isActive) {
            if isActive && lock.isLocked {
                await lock.unlock(with: DeviceAuthenticator())
            }
        }
    }
}

struct RouteView: View {
    @Environment(AppModel.self) private var app
    let route: Route

    var body: some View {
        switch route {
        case .session(let id):
            SessionDetailScreen(sessionID: id)
        case .group(let id):
            GroupDetailScreen(app: app, groupID: id)
        case .marking(let group, let capture):
            MarkingLoader(groupID: group, captureID: capture)
        case .firearm(let id):
            if let firearm = app.firearm(id) {
                FirearmDetailScreen(app: app, firearm: firearm)
            } else {
                ContentUnavailableView("Firearm not found", systemImage: "questionmark.circle")
            }
        case .accessory(let id):
            AccessoryDetailScreen(accessoryID: id)
        }
    }
}

extension View {
    /// Every tab's stack resolves the same routes.
    func routes() -> some View {
        navigationDestination(for: Route.self) { RouteView(route: $0) }
    }
}
