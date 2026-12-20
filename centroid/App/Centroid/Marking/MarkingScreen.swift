import CentroidAppModel
import SwiftUI
import UIKit

/// Loads the original photo for marking. Marks are placed in the photo's own pixels.
struct MarkingLoader: View {
    @Environment(AppModel.self) private var app
    let groupID: GroupID
    let captureID: CaptureID

    struct Loaded {
        let group: ShotGroup
        let capture: Capture
        let image: UIImage
        let size: PixelSize
        /// A grayscale copy for finding the template and the holes, and original pixels per pixel of it.
        let gray: (image: GrayImage, scale: Double)?
    }

    @State private var loaded: Loaded?
    @State private var failed = false

    var body: some View {
        Group {
            if let loaded {
                MarkingScreen(app: app, loaded: loaded)
            } else if failed {
                ContentUnavailableView("Photo unavailable", systemImage: "photo.badge.exclamationmark",
                                       description: Text("The original couldn't be read."))
            } else {
                ProgressView()
            }
        }
        .task { await load() }
    }

    private func load() async {
        guard let group = try? app.store.group(groupID),
              let capture = try? app.store.capture(captureID),
              let data = try? app.store.originalData(of: captureID) else {
            failed = true
            return
        }
        let decoded = await Task.detached(priority: .userInitiated) {
            (PhotoFile.downsample(data, maxPixel: 3000), PhotoFile.uprightSize(of: data), PhotoFile.grayscale(data))
        }.value
        guard let image = decoded.0, let size = decoded.1 else {
            failed = true
            return
        }
        loaded = Loaded(group: group, capture: capture, image: image, size: size, gray: decoded.2)
    }
}

/// Numbered marks on the photo. Tap to add, drag to move with a magnified inset that
/// keeps the photo visible, or use the buttons below instead of gestures. On opening, the
/// template's marks and the holes are looked for; what is found is shown as suggestions
/// to confirm or remove.
struct MarkingScreen: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model: MarkingModel
    let image: UIImage
    let size: PixelSize
    let gray: (image: GrayImage, scale: Double)?

    @State private var zoom: CGFloat = 1
    @State private var drag: DragState?
    @State private var pageCorners: [ImagePoint]?
    @State private var printCheck: ScaleCheck?
    @State private var customSize = false

    struct DragState: Equatable {
        let id: UUID
        var location: CGPoint
    }

    init(app: AppModel, loaded: MarkingLoader.Loaded) {
        _model = State(initialValue: MarkingModel(app: app, group: loaded.group, capture: loaded.capture, imageSize: loaded.size))
        image = loaded.image
        size = loaded.size
        gray = loaded.gray
    }

    private enum TapMode { case marks, calibration, pageCorners }

    private var mode: TapMode {
        if let c = model.calibration, !c.isComplete { return .calibration }
        if let corners = pageCorners, corners.count < 4 { return .pageCorners }
        return .marks
    }

    private var prompt: String? {
        switch mode {
        case .calibration: return model.calibration?.prompt
        case .pageCorners:
            let names = ["top-left", "top-right", "bottom-right", "bottom-left"]
            return "Tap the \(names[pageCorners?.count ?? 0]) corner of the paper"
        case .marks:
            if model.isLocating { return "Looking for the template's marks…" }
            if model.isDetecting { return "Looking for holes…" }
            return model.marks.isEmpty ? "Tap each hole to mark it" : nil
        }
    }

    /// Finds the template's marks if the photo isn't calibrated, then the holes if none are
    /// marked and no search has run on this photo before.
    private func findOnOpen() async {
        guard let gray else { return }
        if model.calibration == nil { await model.locateTemplate(in: gray.image, imageScale: gray.scale) }
        if model.marks.isEmpty, model.detection == nil, model.detectionBlocker == nil {
            await model.findHoles(in: gray.image, imageScale: gray.scale)
        }
    }

    private func findHoles() {
        guard let gray else { return }
        Task { await model.findHoles(in: gray.image, imageScale: gray.scale) }
    }

    var body: some View {
        VStack(spacing: 0) {
            photo
            Divider()
            ScrollView {
                MarkingControls(model: model, pageCorners: $pageCorners, printCheck: $printCheck, customSize: $customSize,
                                zoom: $zoom, nudgeStep: nudgeStep, findHoles: gray == nil ? nil : findHoles) {
                    if model.accept() { dismiss() }
                } saveForLater: {
                    model.saveForLater()
                    dismiss()
                }
                .padding()
            }
            .frame(maxHeight: 320)
            .background(Theme.canvas)
        }
        .navigationTitle("Mark shots")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { model.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                    .disabled(!model.canUndo)
                Button { model.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                    .disabled(!model.canRedo)
            }
        }
        .sheet(isPresented: $customSize) {
            CustomSheetSize { w, h in model.beginCalibration(.paper(widthMM: w, heightMM: h, name: "Custom")) }
        }
        .onChange(of: model.calibration?.isComplete) { _, complete in
            guard complete == true, !model.calibrationWasFound else { return }
            model.saveCalibration()
            // Calibrated by hand: look for holes if nothing is marked yet.
            if model.marks.isEmpty, model.detection == nil, model.detectionBlocker == nil { findHoles() }
        }
        .task { await findOnOpen() }
    }

    // MARK: Photo

    /// Image pixels per screen point at the current zoom, set during layout.
    @State private var scale: CGFloat = 1

    private var nudgeStep: Double { max(1, Double(1 / scale)) }

    private var photo: some View {
        GeometryReader { geo in
            let fit = min(geo.size.width / size.width, geo.size.height / size.height)
            let canvas = CGSize(width: size.width * fit * zoom, height: size.height * fit * zoom)
            let pointsPerPixel = canvas.width / size.width
            ScrollView([.horizontal, .vertical], showsIndicators: false) {
                ZStack(alignment: .topLeading) {
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: canvas.width, height: canvas.height)
                        .accessibilityLabel("Target photo")
                        .accessibilityHint(prompt ?? "Tap to add a mark")
                    overlays(pointsPerPixel: pointsPerPixel)
                }
                .frame(width: canvas.width, height: canvas.height)
                .contentShape(Rectangle())
                .coordinateSpace(.named("photo"))
                .onTapGesture(coordinateSpace: .named("photo")) { location in
                    tap(ImagePoint(x: location.x / pointsPerPixel, y: location.y / pointsPerPixel), pointsPerPixel: pointsPerPixel)
                }
                .frame(minWidth: geo.size.width, minHeight: geo.size.height)
            }
            .scrollDisabled(zoom == 1)
            .overlay(alignment: .topTrailing) {
                if let drag {
                    Loupe(image: image, canvas: canvas, center: drag.location)
                        .padding(10)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .top) {
                if let prompt {
                    Text(prompt)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, 8)
                        .allowsHitTesting(false)
                }
            }
            .onAppear { scale = pointsPerPixel }
            .onChange(of: pointsPerPixel) { _, value in scale = value }
        }
        .background(Color.black)
    }

    @ViewBuilder
    private func overlays(pointsPerPixel: CGFloat) -> some View {
        if let c = model.calibration {
            ForEach(Array(c.points.enumerated()), id: \.offset) { i, p in
                ReferenceDot(label: "\(i + 1)")
                    .position(x: p.x * pointsPerPixel, y: p.y * pointsPerPixel)
                    .accessibilityLabel("Reference point \(i + 1)")
            }
        }
        if let corners = pageCorners {
            ForEach(Array(corners.enumerated()), id: \.offset) { i, p in
                ReferenceDot(label: "P\(i + 1)")
                    .position(x: p.x * pointsPerPixel, y: p.y * pointsPerPixel)
            }
        }
        ForEach(model.marks) { mark in
            let number = model.number(of: mark.id) ?? 0
            let isDragging = drag?.id == mark.id
            let position = isDragging ? drag!.location : CGPoint(x: mark.position.x * pointsPerPixel, y: mark.position.y * pointsPerPixel)
            MarkDot(number: number, count: mark.count, selected: model.selection == mark.id,
                    suggested: mark.isSuggested, needsDecision: mark.needsDecision)
                .opacity(isDragging ? 0.45 : 1)
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named("photo"))
                        .onChanged { value in
                            model.selection = mark.id
                            drag = DragState(id: mark.id, location: value.location)
                        }
                        .onEnded { value in
                            model.move(mark.id, to: ImagePoint(x: value.location.x / pointsPerPixel, y: value.location.y / pointsPerPixel))
                            drag = nil
                        }
                )
                .onTapGesture { model.selection = mark.id }
                .position(position)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Format.markLabel(number: number, target: model.target(of: mark), count: mark.count))
                .accessibilityValue(mark.needsDecision ? "Suggested, needs a decision" : mark.isSuggested ? "Suggested" : "")
                .accessibilityAddTraits(model.selection == mark.id ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { model.selection = mark.id }
                .accessibilityAction(named: "Confirm") { model.confirm(mark.id) }
                .accessibilityAction(named: "Remove") { model.remove(mark.id) }
                .accessibilityAction(named: "Move up") { model.nudge(mark.id, dx: 0, dy: -nudgeStep * 2) }
                .accessibilityAction(named: "Move down") { model.nudge(mark.id, dx: 0, dy: nudgeStep * 2) }
                .accessibilityAction(named: "Move left") { model.nudge(mark.id, dx: -nudgeStep * 2, dy: 0) }
                .accessibilityAction(named: "Move right") { model.nudge(mark.id, dx: nudgeStep * 2, dy: 0) }
        }
    }

    private func tap(_ p: ImagePoint, pointsPerPixel: CGFloat) {
        switch mode {
        case .calibration:
            model.calibration?.place(p)
        case .pageCorners:
            pageCorners?.append(p)
            if let corners = pageCorners, corners.count == 4, let template = model.template, let marks = model.calibration?.points {
                printCheck = template.printScale(markPixels: marks, pageCornerPixels: corners)
                pageCorners = nil
            }
        case .marks:
            if let hit = model.mark(near: p, radius: Double(22 / pointsPerPixel)) {
                model.selection = hit.id
            } else {
                model.add(at: p)
            }
        }
    }
}

/// A confirmed mark is a solid ring. A suggestion is dashed, and one that needs a decision
/// is drawn in the accent color with a question mark.
struct MarkDot: View {
    let number: Int
    let count: Int
    let selected: Bool
    var suggested = false
    var needsDecision = false

    private var color: Color { needsDecision ? Theme.accent : Theme.mark }

    var body: some View {
        ZStack {
            Circle()
                .stroke(selected ? Color.white : color,
                        style: StrokeStyle(lineWidth: selected ? 3 : 2, dash: suggested ? [4, 3] : []))
                .background(Circle().fill(color.opacity(suggested ? 0.12 : 0.25)))
                .frame(width: 26, height: 26)
            if needsDecision {
                Text("?")
                    .font(.system(size: 13, weight: .heavy))
                    .foregroundStyle(.white)
                    .shadow(color: .black, radius: 1)
            }
            Text(count > 1 ? "\(number)×\(count)" : "\(number)")
                .font(.system(size: 11, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .shadow(color: .black, radius: 1)
                .offset(y: -20)
        }
        .frame(width: 44, height: 44)
        .contentShape(Circle())
    }
}

struct ReferenceDot: View {
    let label: String

    var body: some View {
        ZStack {
            Rectangle()
                .stroke(Theme.calibration, lineWidth: 2)
                .frame(width: 18, height: 18)
            Rectangle().fill(Theme.calibration).frame(width: 2, height: 2)
            Text(label)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 3)
                .background(Theme.calibration)
                .offset(x: 18, y: -14)
        }
        .allowsHitTesting(false)
    }
}

/// A magnified view of the photo around the finger, with a crosshair at the mark.
struct Loupe: View {
    let image: UIImage
    let canvas: CGSize
    let center: CGPoint
    var magnification: CGFloat = 3
    var diameter: CGFloat = 120

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .frame(width: canvas.width * magnification, height: canvas.height * magnification)
            .offset(x: diameter / 2 - center.x * magnification, y: diameter / 2 - center.y * magnification)
            .frame(width: diameter, height: diameter, alignment: .topLeading)
            .clipped()
            .overlay {
                ZStack {
                    Rectangle().fill(Theme.mark).frame(width: 1, height: 22)
                    Rectangle().fill(Theme.mark).frame(width: 22, height: 1)
                    Circle().stroke(Theme.mark, lineWidth: 1.5).frame(width: 26, height: 26)
                }
            }
            .clipShape(Circle())
            .overlay(Circle().stroke(Color.white, lineWidth: 2))
            .shadow(radius: 6)
            .accessibilityHidden(true)
    }
}

/// Counts, the selected mark's controls, calibration and the live result.
private struct MarkingControls: View {
    @Bindable var model: MarkingModel
    @Binding var pageCorners: [ImagePoint]?
    @Binding var printCheck: ScaleCheck?
    @Binding var customSize: Bool
    @Binding var zoom: CGFloat
    let nudgeStep: Double
    /// Nil when the photo couldn't be read for searching.
    let findHoles: (() -> Void)?
    let accept: () -> Void
    let saveForLater: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            counts
            if let id = model.selection, let mark = model.marks.first(where: { $0.id == id }) {
                selectedMark(mark)
            }
            suggestions
            calibration
            holeDiameter
            result
            HStack {
                Picker("Zoom", selection: $zoom) {
                    Text("1×").tag(CGFloat(1))
                    Text("2×").tag(CGFloat(2))
                    Text("4×").tag(CGFloat(4))
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 180)
                Spacer()
            }
            if let blocker = model.acceptBlocker, model.shotCount > 0 {
                Text(blocker).font(.footnote).foregroundStyle(Theme.accent)
            } else if model.suggestionCount > 0 {
                Text("Accepting confirms the \(model.suggestionCount) suggested \(model.suggestionCount == 1 ? "hole" : "holes") as they are.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Button(action: saveForLater) {
                    Text("Save for later").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button(action: accept) {
                    Text("Accept").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.acceptBlocker != nil)
            }
            .controlSize(.large)
        }
    }

    /// Searching for holes and working through what was found.
    @ViewBuilder
    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if model.isDetecting {
                    ProgressView().controlSize(.small)
                    Text("Looking for holes…").font(.subheadline)
                } else if let run = model.detection {
                    Label(run.proposed == 0 ? "No holes found" : "Found \(Format.holes(run.proposed))", systemImage: "sparkle.magnifyingglass")
                        .font(.subheadline)
                } else {
                    Label("Find holes automatically", systemImage: "sparkle.magnifyingglass").font(.subheadline)
                }
                Spacer()
                if let findHoles {
                    Button(model.detection == nil ? "Find holes" : "Search again", action: findHoles)
                        .buttonStyle(.bordered)
                        .disabled(model.isDetecting || model.detectionBlocker != nil)
                }
            }
            if let blocker = model.detectionBlocker, !model.isDetecting {
                Text(blocker).font(.footnote).foregroundStyle(.secondary)
            }
            if model.suggestionCount > 0 {
                let undecided = model.undecidedCount
                let clear = model.suggestionCount - undecided
                Text("Dashed rings are suggestions. Tap one to check it, drag it to correct it, or remove it.")
                    .font(.footnote).foregroundStyle(.secondary)
                HStack {
                    if clear > 0 {
                        Button("Confirm \(clear) clear") { model.confirmClearSuggestions() }
                            .buttonStyle(.bordered)
                    }
                    if undecided > 0, let next = model.nextUndecided {
                        Button("Check \(undecided) unclear") { model.selection = next.id }
                            .buttonStyle(.bordered)
                            .tint(Theme.accent)
                    }
                }
            }
            if let run = model.detection, !model.isDetecting, run.proposed == 0 || model.undecidedCount > 0 {
                Text("Holes show best with something dark behind the paper, in even light.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// Used for finding holes and for scoring by the edge of the hole.
    @ViewBuilder
    private var holeDiameter: some View {
        if model.isCalibrated {
            HStack {
                Text("Hole diameter")
                Spacer()
                TextField("mm", value: $model.holeDiameterMM, format: .number.precision(.fractionLength(1)))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 70)
                Text("mm").foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .monospacedDigit()
        }
    }

    private var counts: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(Format.shots(model.shotCount))")
                    .font(.title3.weight(.semibold)).monospacedDigit()
                if let expected = model.expectedShots {
                    Text("of \(expected) expected").foregroundStyle(.secondary)
                }
                Spacer()
                Stepper("Misses: \(model.misses)", value: Binding(get: { model.misses }, set: { model.setMisses($0) }), in: 0...99)
                    .monospacedDigit()
                    .fixedSize()
            }
            if let d = model.discrepancy {
                Label("\(abs(d)) \(d > 0 ? "more" : "fewer") than expected. The difference is kept for review.",
                      systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(Theme.accent)
            }
        }
    }

    private func selectedMark(_ mark: CentroidAppModel.Mark) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Mark \(model.number(of: mark.id) ?? 0)").font(.headline)
                if mark.isSuggested {
                    Text(mark.confidence.map { "Suggested · \(Int(($0 * 100).rounded()))%" } ?? "Suggested")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(mark.needsDecision ? Theme.accent : .secondary)
                }
                Spacer()
                if mark.isSuggested {
                    Button { model.confirm(mark.id) } label: {
                        Label("Confirm", systemImage: "checkmark")
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button(role: .destructive) { model.remove(mark.id) } label: {
                    Label(mark.isSuggested ? "Not a hole" : "Remove", systemImage: "trash")
                }
                .buttonStyle(.bordered)
            }
            if let concern = mark.concern {
                Label(concern, systemImage: "questionmark.circle")
                    .font(.footnote).foregroundStyle(Theme.accent)
            }
            HStack(alignment: .center, spacing: 16) {
                Stepper("Shots in this hole: \(mark.count)",
                        value: Binding(get: { mark.count }, set: { model.setCount(mark.id, $0) }), in: 1...20)
                    .monospacedDigit()
                NudgePad { dx, dy in model.nudge(mark.id, dx: dx * nudgeStep * 2, dy: dy * nudgeStep * 2) }
            }
            if mark.count > 1 {
                Text("Overlapping shots are counted but not used to measure the group.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
    }

    private var calibration: some View {
        HStack {
            if model.isLocating {
                ProgressView().controlSize(.small)
                Text("Looking for the template…").font(.subheadline)
            } else if model.isCalibrated {
                VStack(alignment: .leading, spacing: 2) {
                    Label(model.calibration?.mode.title ?? "Calibrated", systemImage: "ruler")
                        .font(.subheadline)
                    if model.calibrationWasFound {
                        Text("Found automatically. Check the four squares sit on the marks.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else if model.calibration != nil {
                Label("Calibrating", systemImage: "ruler").font(.subheadline)
                Button("Undo point") { model.calibration?.removeLast() }
                    .buttonStyle(.borderless)
                    .disabled(model.calibration?.points.isEmpty ?? true)
            } else {
                Label("Not calibrated", systemImage: "ruler").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("Centroid target, Letter") { model.beginCalibration(.template(.letterSingleBull, bull: 0)) }
                Button("Centroid target, A4") { model.beginCalibration(.template(.a4SingleBull, bull: 0)) }
                Button("Letter sheet corners") { model.beginCalibration(.letter) }
                Button("A4 sheet corners") { model.beginCalibration(.a4) }
                Button("Other known size…") { customSize = true }
                if model.template != nil && model.isCalibrated {
                    Divider()
                    Button("Check print scale") { pageCorners = []; printCheck = nil }
                }
                if model.calibration != nil {
                    Divider()
                    Button("Remove calibration", role: .destructive) { model.clearCalibration() }
                }
            } label: {
                Text(model.isCalibrated ? "Change" : "Calibrate")
            }
        }
    }

    @ViewBuilder
    private var result: some View {
        if let check = printCheck {
            Label(check.agrees
                  ? String(format: "Printed at %.1f%% of actual size: fine.", check.ratio * 100)
                  : String(format: "Printed at %.1f%% of actual size. Measurements will be off; reprint at Actual size.", check.ratio * 100),
                  systemImage: check.agrees ? "checkmark.seal" : "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(check.agrees ? Theme.good : Theme.accent)
        }
        let e = model.evaluation
        if e.needsCalibration {
            Text("Calibrate to measure. Shots are counted either way, and a photo without scale can still be saved.")
                .font(.footnote).foregroundStyle(.secondary)
        } else if let m = e.metrics {
            VStack(alignment: .leading, spacing: 4) {
                if let c = m.centerOffset { ValueRow(label: "Center", value: Format.offset(c)) }
                ValueRow(label: "Mean radius", value: Format.millimeters(m.meanRadius))
                ValueRow(label: "Extreme spread", value: Format.millimeters(m.extremeSpread))
                if m.count < 2 {
                    Text("One located shot gives a center but not a spread.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
        }
        if let s = model.score {
            ValueRow(label: "Score", value: "\(s.total)\(s.xCount > 0 ? " · \(s.xCount)X" : "")\(s.isComplete ? "" : " · \(s.unresolved) unresolved")")
                .font(.subheadline.weight(.semibold))
            if s.ambiguous > 0 {
                Label("\(s.ambiguous) on a scoring line. Check them.", systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(Theme.accent)
            }
        }
    }
}

/// Arrow buttons: the tap alternative to dragging a mark.
struct NudgePad: View {
    let nudge: (Double, Double) -> Void

    var body: some View {
        Grid(horizontalSpacing: 2, verticalSpacing: 2) {
            GridRow {
                Color.clear.frame(width: 1, height: 1)
                arrow("chevron.up", "Move up") { nudge(0, -1) }
                Color.clear.frame(width: 1, height: 1)
            }
            GridRow {
                arrow("chevron.left", "Move left") { nudge(-1, 0) }
                Color.clear.frame(width: 1, height: 1)
                arrow("chevron.right", "Move right") { nudge(1, 0) }
            }
            GridRow {
                Color.clear.frame(width: 1, height: 1)
                arrow("chevron.down", "Move down") { nudge(0, 1) }
                Color.clear.frame(width: 1, height: 1)
            }
        }
    }

    private func arrow(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 30, height: 30)
        }
        .buttonStyle(.bordered)
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(label)
    }
}

/// A plain sheet of known size, for calibrating from its corners.
struct CustomSheetSize: View {
    @Environment(\.dismiss) private var dismiss
    let done: (Double, Double) -> Void
    @State private var width: Double?
    @State private var height: Double?
    @State private var inches = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Unit", selection: $inches) {
                        Text("Inches").tag(true)
                        Text("Millimeters").tag(false)
                    }
                    .pickerStyle(.segmented)
                    TextField("Width", value: $width, format: .number).keyboardType(.decimalPad)
                    TextField("Height", value: $height, format: .number).keyboardType(.decimalPad)
                } footer: {
                    Text("Measure the paper itself. Distance to the target can't set the scale.")
                }
            }
            .navigationTitle("Sheet size")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Use") {
                        guard let width, let height, width > 0, height > 0 else { return }
                        let factor = inches ? 25.4 : 1
                        done(width * factor, height * factor)
                        dismiss()
                    }
                    .disabled((width ?? 0) <= 0 || (height ?? 0) <= 0)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
