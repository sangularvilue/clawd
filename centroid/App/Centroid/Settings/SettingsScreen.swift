import CentroidAppModel
import SwiftUI
import UniformTypeIdentifiers

struct SettingsScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKey.appearance) private var appearance = Appearance.dark
    @AppStorage(SettingsKey.lockEnabled) private var lockEnabled = false
    @AppStorage(SettingsKey.lockTimeout) private var lockTimeout = 60.0
    @State private var exporting = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    Picker("Theme", selection: $appearance) {
                        ForEach(Appearance.allCases) { a in Text(a.title).tag(a) }
                    }
                }

                Section {
                    Toggle("Lock with Face ID or passcode", isOn: Binding(
                        get: { lockEnabled },
                        set: { on in
                            Task {
                                // Turning the lock on or off asks for authentication first.
                                if await DeviceAuthenticator().authenticate(reason: on ? "Turn on the journal lock" : "Turn off the journal lock") {
                                    lockEnabled = on
                                }
                            }
                        }
                    ))
                    .disabled(!DeviceAuthenticator.isAvailable)
                    if lockEnabled {
                        Picker("Lock after", selection: $lockTimeout) {
                            Text("Immediately").tag(0.0)
                            Text("1 minute").tag(60.0)
                            Text("5 minutes").tag(300.0)
                            Text("15 minutes").tag(900.0)
                        }
                    }
                } header: {
                    Text("Privacy")
                } footer: {
                    Text(DeviceAuthenticator.isAvailable
                         ? "The journal is always hidden in the app switcher. Reminder notifications never name a firearm."
                         : "Set a device passcode to use the lock. The journal is always hidden in the app switcher.")
                }

                Section {
                    TemplateShareLinks()
                } header: {
                    Text("Printable targets")
                } footer: {
                    Text("Print at Actual size (100%). Each sheet has four registration marks for calibration, a 100 mm bar to check with a ruler, and a template code with nothing personal in it.")
                }

                Section {
                    Button { exporting = true } label: { Label("Export CSV", systemImage: "tablecells") }
                    NavigationLink { BackupScreen() } label: { Label("Back up and restore", systemImage: "externaldrive") }
                } header: {
                    Text("Your data")
                } footer: {
                    Text("Centroid works fully offline and has no account. Your journal is included in your iPhone's own encrypted backup. Private details are sealed with a key that stays on this iPhone, so to move them to a new phone use a private backup.")
                }
            }
            .themedBackground()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $exporting) { ExportSheet() }
        }
    }
}

/// Share links for the printable Letter and A4 targets.
struct TemplateShareLinks: View {
    var body: some View {
        ForEach(PrintedTemplate.catalog, id: \.code) { template in
            ShareLink(item: TemplateFile(template: template), preview: SharePreview("Centroid target \(template.code)")) {
                Label("\(template.paper == .letter ? "Letter" : "A4") target (\(template.code))", systemImage: "printer")
            }
        }
    }
}

struct TemplateFile: Transferable {
    let template: PrintedTemplate

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .pdf) { file in
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("Centroid-\(file.template.code)-v\(file.template.version).pdf")
            try TemplatePDF.render(file.template).write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

/// Backups go to a folder the user picks in Files. A private backup also carries the
/// sealed details, re-encrypted under a passphrase, and needs authentication first.
struct BackupScreen: View {
    @Environment(AppModel.self) private var app
    @State private var includePrivate = false
    @State private var passphrase = ""
    @State private var confirmPassphrase = ""
    /// One folder picker for both purposes: SwiftUI supports one file importer per view.
    @State private var showingPicker = false
    @State private var purpose: FolderPurpose = .destination
    enum FolderPurpose { case destination, backup }
    @State private var status: String?
    @State private var pendingRestore: URL?
    @State private var restorePassphrase = ""
    @State private var preview: RestorePreview?

    var body: some View {
        Form {
            Section {
                Toggle("Include private details", isOn: $includePrivate)
                if includePrivate {
                    SecureField("Passphrase", text: $passphrase)
                    SecureField("Repeat passphrase", text: $confirmPassphrase)
                    if !passphrase.isEmpty && passphrase != confirmPassphrase {
                        Text("The passphrases don't match.").font(.caption).foregroundStyle(Theme.accent)
                    }
                }
                Button("Back up to a folder…") { startBackup() }
                    .disabled(includePrivate && (passphrase.count < 8 || passphrase != confirmPassphrase))
            } header: {
                Text("Back up")
            } footer: {
                Text(includePrivate
                     ? "Serials, receipts and other private details are included, encrypted with this passphrase. Without it they can't be recovered. Use at least 8 characters."
                     : "Everything except private details: records as versioned JSON and every original photo. Restoring it is safe to repeat.")
            }

            Section {
                Button("Restore from a backup folder…") { purpose = .backup; showingPicker = true }
                if let url = pendingRestore {
                    SecureField("Passphrase, for a private backup", text: $restorePassphrase)
                    Button("Check what would change") { preview = DataTransfer(app: app).preview(url, passphrase: restorePassphrase.isEmpty ? nil : restorePassphrase) }
                    if let preview {
                        ForEach(DataTransfer.describe(preview), id: \.self) { line in
                            Text(line).font(.footnote)
                        }
                        Button("Restore") {
                            if let done = DataTransfer(app: app).restore(url, passphrase: restorePassphrase.isEmpty ? nil : restorePassphrase) {
                                status = "Restored \(done.newRecords) records."
                                url.stopAccessingSecurityScopedResource()
                                pendingRestore = nil
                                self.preview = nil
                            }
                        }
                        .disabled(preview.newRecords == 0)
                    }
                }
            } header: {
                Text("Restore")
            } footer: {
                Text("You'll see counts and conflicts before anything changes. Records already here are never overwritten.")
            }

            if let status {
                Section { Text(status).font(.footnote) }
            }
        }
        .themedBackground()
        .navigationTitle("Back up and restore")
        .fileImporter(isPresented: $showingPicker, allowedContentTypes: [.folder]) { result in
            guard case .success(let folder) = result else { return }
            switch purpose {
            case .destination: writeBackup(into: folder)
            case .backup:
                pendingRestore?.stopAccessingSecurityScopedResource()
                _ = folder.startAccessingSecurityScopedResource()
                pendingRestore = folder
                preview = nil
            }
        }
    }

    private func startBackup() {
        guard includePrivate else {
            purpose = .destination
            showingPicker = true
            return
        }
        Task {
            if await DeviceAuthenticator().authenticate(reason: "Back up private details") {
                purpose = .destination
                showingPicker = true
            } else {
                status = "A private backup needs authentication."
            }
        }
    }

    private func writeBackup(into parent: URL) {
        let scoped = parent.startAccessingSecurityScopedResource()
        defer { if scoped { parent.stopAccessingSecurityScopedResource() } }
        let name = "Centroid backup \(Format.isoDay.string(from: Date()))\(includePrivate ? " (private)" : "")"
        var folder = parent.appendingPathComponent(name, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: folder.path) {
            folder = parent.appendingPathComponent("\(name) \(n)", isDirectory: true)
            n += 1
        }
        if DataTransfer(app: app).backup(into: folder, includePrivate: includePrivate, passphrase: includePrivate ? passphrase : nil) != nil {
            status = "Saved “\(folder.lastPathComponent)”."
            passphrase = ""
            confirmPassphrase = ""
        }
    }
}
