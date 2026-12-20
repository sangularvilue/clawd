import CentroidAppModel
import SwiftUI

@main
struct CentroidApp: App {
    @State private var launch = Launch()

    var body: some Scene {
        WindowGroup {
            switch launch.state {
            case .ready(let app):
                AppShell(app: app)
            case .failed(let message):
                LaunchFailureView(message: message)
            }
        }
    }
}

/// Opens the journal on this device. Nothing here touches the network.
@MainActor
final class Launch {
    enum State {
        case ready(AppModel)
        case failed(String)
    }

    let state: State

    init() {
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let directory = support.appendingPathComponent("Journal", isDirectory: true)
            let store = try CentroidStore(directory: directory, keys: KeychainKeyProvider())
            state = .ready(AppModel(store: store))
        } catch {
            state = .failed(AppModel.describe(error))
        }
    }
}

struct LaunchFailureView: View {
    let message: String

    var body: some View {
        ContentUnavailableView {
            Label("Centroid couldn't open your journal", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        }
    }
}
