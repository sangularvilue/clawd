import CentroidAppModel
import Photos
import PhotosUI
import SwiftUI
import UIKit

/// Camera, framing guide, Photos picker and the active setup strip.
struct ScanScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(SessionFlow.self) private var flow
    @State private var camera = Camera()
    @State private var path = NavigationPath()
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var editing: Chip.Kind?
    @State private var changingSetup = false
    @State private var closing = false

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if flow.session == nil {
                    StartSessionPanel(editing: $editing, pickedPhoto: $pickedPhoto)
                } else {
                    captureView
                }
            }
            .navigationTitle(flow.session == nil ? "New session" : "Scan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if flow.session != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button { changingSetup = true } label: { Label("Change setup…", systemImage: "wrench.and.screwdriver") }
                                .disabled(flow.defaults.firearmID == nil)
                            Button { closing = true } label: { Label("End session…", systemImage: "flag.checkered") }
                        } label: {
                            Label("Session", systemImage: "ellipsis.circle")
                        }
                    }
                }
            }
            .routes()
            .sheet(item: $editing) { kind in
                CaptureDefaultsSheet(focus: kind, changeSetup: {
                    editing = nil
                    changingSetup = true
                })
            }
            .sheet(isPresented: $changingSetup) {
                if let draft = flow.setupDraft() {
                    SetupChangeSheet(draft: draft, lastGroup: flow.groups.last { $0.firearmID == draft.firearm.id },
                                     previousGroups: flow.previousGroups(for: draft.firearm.id)) {
                        flow.refresh()
                    }
                }
            }
            .sheet(isPresented: $closing) { SessionCloseSheet() }
            .onChange(of: pickedPhoto) { _, item in
                guard let item else { return }
                pickedPhoto = nil
                Task { await importPhoto(item) }
            }
            .sensoryFeedback(.success, trigger: flow.lastSaved?.capture.id)
            .task(id: app.changeCount) { flow.refresh() }
        }
    }

    private var captureView: some View {
        VStack(spacing: 0) {
            ChipStrip(chips: flow.chips) { editing = $0 }
                .padding(.vertical, 8)
            ZStack {
                switch camera.status {
                case .ready:
                    CameraPreview(session: camera.session)
                    FramingGuide()
                case .denied:
                    CameraUnavailable(
                        title: "Camera access is off",
                        message: "You can still import photos of your targets. To use the camera, allow it in Settings."
                    ) {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                case .unavailable:
                    CameraUnavailable(title: "No camera available", message: "Import photos of your targets instead.", openSettings: nil)
                case .idle:
                    Color.black
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
            .overlay(alignment: .top) {
                if let saved = flow.lastSaved {
                    SavedBanner(saved: saved) {
                        path.append(Route.marking(saved.group.id, saved.capture.id))
                    }
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            controls
        }
        .background(Theme.canvas)
        .task {
            await camera.start()
        }
        .onDisappear { camera.stop() }
    }

    private var controls: some View {
        HStack {
            PhotosPicker(selection: $pickedPhoto, matching: .images, photoLibrary: .shared()) {
                Label("Photos", systemImage: "photo.on.rectangle")
                    .labelStyle(.iconOnly)
                    .font(.title2)
                    .frame(width: 56, height: 56)
            }
            .accessibilityLabel("Import from Photos")
            Spacer()
            Button {
                Task { await shoot() }
            } label: {
                ZStack {
                    Circle().stroke(Theme.accent, lineWidth: 4).frame(width: 74, height: 74)
                    Circle().fill(camera.isCapturing ? Color.gray : Color.white).frame(width: 60, height: 60)
                }
            }
            .disabled(camera.status != .ready || camera.isCapturing)
            .accessibilityLabel("Take photo")
            Spacer()
            Text("\(flow.groups.count)")
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .frame(width: 56, height: 56)
                .accessibilityLabel("\(Format.groups(flow.groups.count)) this session")
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 14)
    }

    private func shoot() async {
        guard let data = await camera.capture() else { return }
        withAnimation { _ = flow.capture(data, source: .camera, capturedAt: Date()) }
    }

    private func importPhoto(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            app.errorMessage = "That photo couldn't be read."
            return
        }
        withAnimation { _ = flow.capture(data, source: .photos, capturedAt: PhotoFile.captureDate(of: data)) }
    }
}

/// Step one of a session: the defaults as chips. One tap starts with all of them.
struct StartSessionPanel: View {
    @Environment(AppModel.self) private var app
    @Environment(SessionFlow.self) private var flow
    @Binding var editing: Chip.Kind?
    @Binding var pickedPhoto: PhotosPickerItem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Check the defaults, then start. Tap any of them to change it.")
                    .foregroundStyle(.secondary)
                ChipGrid(chips: flow.chips) { editing = $0 }
                Button {
                    flow.start()
                } label: {
                    Label("Start session", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                PhotosPicker(selection: $pickedPhoto, matching: .images, photoLibrary: .shared()) {
                    Label("Start with a photo from your library", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                if app.firearms.isEmpty {
                    Text("No firearm yet. Targets can be saved unassigned and organized later.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(20)
        }
        .background(Theme.canvas)
    }
}

struct ChipView: View {
    let chip: Chip

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(chip.title).font(.caption2).foregroundStyle(.secondary)
            Text(chip.value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(chip.isSet ? Color.primary : Color.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(chip.isSet ? Theme.accent.opacity(0.6) : Color.secondary.opacity(0.3), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(chip.title): \(chip.value)")
        .accessibilityHint("Double-tap to change")
        .accessibilityAddTraits(.isButton)
    }
}

/// The active setup strip above the camera.
struct ChipStrip: View {
    let chips: [Chip]
    let edit: (Chip.Kind) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(chips) { chip in
                    Button { edit(chip.kind) } label: { ChipView(chip: chip) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
        }
    }
}

struct ChipGrid: View {
    let chips: [Chip]
    let edit: (Chip.Kind) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], alignment: .leading, spacing: 10) {
            ForEach(chips) { chip in
                Button { edit(chip.kind) } label: {
                    ChipView(chip: chip).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// A Letter-proportioned frame to line the sheet up with.
struct FramingGuide: View {
    var body: some View {
        GeometryReader { geo in
            let aspect = 215.9 / 279.4
            let height = min(geo.size.height * 0.88, geo.size.width * 0.9 / aspect)
            let width = height * aspect
            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color.white.opacity(0.85), style: StrokeStyle(lineWidth: 1.5, dash: [8, 6]))
                    .frame(width: width, height: height)
                Text("Fit the whole sheet in the frame, square-on")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(.black.opacity(0.55)))
                    .foregroundStyle(.white)
                    .offset(y: height / 2 + 18)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct CameraUnavailable: View {
    let title: String
    let message: String
    let openSettings: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "camera.badge.ellipsis").font(.largeTitle).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let openSettings {
                Button("Open Settings", action: openSettings).buttonStyle(.bordered)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
    }
}

/// Shown at once after a capture: the original is already on disk.
struct SavedBanner: View {
    let saved: SavedCapture
    let review: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.good)
            Text(saved.confirmation).font(.subheadline.weight(.semibold))
            Spacer(minLength: 8)
            Button("Review", action: review)
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }
}

/// Edits the defaults behind the chips.
struct CaptureDefaultsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(SessionFlow.self) private var flow
    @Environment(\.dismiss) private var dismiss
    let focus: Chip.Kind
    let changeSetup: () -> Void
    @State private var venue = ""
    @State private var fireChoices = FireType.standard

    var body: some View {
        @Bindable var flow = flow
        NavigationStack {
            ScrollViewReader { proxy in
                Form {
                    Section("Firearm") {
                        Picker("Firearm", selection: $flow.defaults.firearmID) {
                            Text("Unassigned").tag(FirearmID?.none)
                            ForEach(app.firearms) { f in
                                Text(f.displayName).tag(Optional(f.id))
                            }
                        }
                        if flow.defaults.firearmID != nil {
                            LabeledContent("Setup", value: flow.activeSetup?.name ?? "Not recorded")
                            Button("Change setup…", action: changeSetup)
                        }
                    }
                    Section {
                        DistanceField(distance: $flow.defaults.distance)
                    } header: {
                        Text("Distance")
                    } footer: {
                        Text("Leave empty if unknown. Groups without a distance stay out of distance charts.")
                    }
                    .id(Chip.Kind.distance)
                    Section {
                        FireTypeFields(fireType: $flow.defaults.fireType, timeLimit: $flow.defaults.timeLimit, choices: fireChoices)
                    } header: {
                        Text("Course of fire")
                    } footer: {
                        Text("Slow, timed or rapid fire, or your own label. Each new target keeps it until you change it.")
                    }
                    .id(Chip.Kind.fire)
                    Section("Ammunition") {
                        TextField("Load or product", text: Binding(
                            get: { flow.defaults.ammunition ?? "" },
                            set: { flow.defaults.ammunition = $0.isEmpty ? nil : $0 }
                        ))
                    }
                    .id(Chip.Kind.ammunition)
                    Section {
                        OptionalNumberField(title: "Not set", value: $flow.defaults.expectedShots)
                    } header: {
                        Text("Shots per group")
                    } footer: {
                        Text("If the marks found differ from this, the difference is kept for review.")
                    }
                    .id(Chip.Kind.shots)
                    Section {
                        TextField("None", text: $venue)
                    } header: {
                        Text("Location")
                    } footer: {
                        Text("Optional. Never included in standard exports.")
                    }
                    .id(Chip.Kind.location)
                }
                .themedBackground()
                .onAppear {
                    fireChoices = app.fireTypeChoices
                    if focus != .firearm && focus != .setup { proxy.scrollTo(focus, anchor: .top) }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if flow.session == nil {
                            flow.pendingVenue = venue.isEmpty ? nil : venue
                        } else if venue != (flow.session?.venue ?? "") {
                            flow.setVenue(venue)
                        }
                        dismiss()
                    }
                }
            }
            .onAppear { venue = (flow.session == nil ? flow.pendingVenue : flow.session?.venue) ?? "" }
        }
        .presentationDetents([.medium, .large])
    }

    private var title: String {
        switch focus {
        case .firearm, .setup: "Firearm and setup"
        case .distance: "Distance"
        case .fire: "Course of fire"
        case .ammunition: "Ammunition"
        case .shots: "Shots"
        case .location: "Location"
        }
    }
}
