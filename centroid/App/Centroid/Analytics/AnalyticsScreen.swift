import CentroidAppModel
import Charts
import SwiftUI

/// Trends at one distance at a time. Every chart point reopens its group, and every
/// group left out is counted with the reason.
struct AnalyticsScreen: View {
    @Environment(AppModel.self) private var app
    @State private var model: AnalyticsModel
    @State private var path = NavigationPath()
    @State private var selectedDate: Date?
    @AppStorage(SettingsKey.analyticsFilters) private var savedFilters = Data()

    init(app: AppModel) {
        let saved = UserDefaults.standard.data(forKey: SettingsKey.analyticsFilters)
            .flatMap { try? JSONDecoder().decode(AnalyticsFilters.self, from: $0) } ?? AnalyticsFilters()
        _model = State(initialValue: AnalyticsModel(app: app, filters: saved))
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if model.distanceOptions.isEmpty {
                    ContentUnavailableView("No measured groups yet", systemImage: "chart.xyaxis.line",
                                           description: Text("Groups with a recorded distance and a calibrated photo appear here."))
                } else {
                    List {
                        filters
                        Section {
                            Text(model.sampleSummary).font(.subheadline.weight(.semibold)).monospacedDigit()
                            ForEach(model.exclusionNotes, id: \.self) { note in
                                Label(note, systemImage: "minus.circle").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        trend
                        if model.points.contains(where: { $0.score != nil }) { scores }
                        distribution
                    }
                    .themedBackground()
                }
            }
            .navigationTitle("Analytics")
            .routes()
            .task(id: app.changeCount) { model.refresh() }
            .onChange(of: model.filters) { _, filters in
                savedFilters = (try? JSONEncoder().encode(filters)) ?? Data()
            }
        }
    }

    private var filters: some View {
        Section {
            Picker("Distance", selection: Binding(
                get: { model.filters.distanceKey },
                set: { model.filters.distanceKey = $0; model.refresh() }
            )) {
                ForEach(model.distanceOptions) { option in
                    Text("\(option.label) · \(option.groupCount)").tag(Optional(option.id))
                }
            }
            Picker("Firearm", selection: Binding(
                get: { model.filters.firearmID },
                set: { model.filters.firearmID = $0; model.refresh() }
            )) {
                Text("All firearms").tag(FirearmID?.none)
                ForEach(app.firearms + app.archivedFirearms) { f in
                    Text(f.displayName).tag(Optional(f.id))
                }
            }
            if !model.combinations.isEmpty {
                Picker("Setup", selection: Binding(
                    get: { model.filters.combinationKey },
                    set: { model.filters.combinationKey = $0; model.refresh() }
                )) {
                    Text("Any setup").tag(String?.none)
                    ForEach(model.combinations, id: \.key) { c in
                        Text(c.name).tag(Optional(c.key))
                    }
                }
            }
            if !model.fireTypes.isEmpty {
                Picker("Course of fire", selection: Binding(
                    get: { model.filters.fireTypeKey },
                    set: { model.filters.fireTypeKey = $0; model.refresh() }
                )) {
                    Text("Any course of fire").tag(String?.none)
                    ForEach(model.fireTypes, id: \.key) { t in
                        Text(t.label).tag(Optional(t.key))
                    }
                }
            }
        } footer: {
            Text("Comparisons stay at one distance. Groups with an unknown distance are never charted.")
        }
    }

    private var trend: some View {
        Section {
            let measured = model.points.filter { $0.meanRadius != nil }
            if measured.isEmpty {
                Text("No group here has two or more located shots on a calibrated photo yet.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Chart {
                    ForEach(measured) { p in
                        LineMark(x: .value("Date", p.date), y: .value("Mean radius (mm)", p.meanRadius ?? 0))
                            .foregroundStyle(Theme.accent.opacity(0.5))
                            .interpolationMethod(.linear)
                        PointMark(x: .value("Date", p.date), y: .value("Mean radius (mm)", p.meanRadius ?? 0))
                            .foregroundStyle(by: .value("Setup", p.setupName))
                            .symbol(by: .value("Setup", p.setupName))
                    }
                    if let median = model.medianMeanRadius {
                        RuleMark(y: .value("Median", median))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            .foregroundStyle(.secondary)
                            .annotation(position: .top, alignment: .leading) {
                                Text("median \(Format.millimeters(median))").font(.caption2).foregroundStyle(.secondary)
                            }
                    }
                    if let selected = nearest(to: selectedDate, in: measured) {
                        RuleMark(x: .value("Selected", selected.date))
                            .foregroundStyle(Theme.accent)
                    }
                }
                .chartXSelection(value: $selectedDate)
                .chartYAxisLabel("mm")
                .frame(height: 220)
                .accessibilityLabel("Mean radius by date")
                if let selected = nearest(to: selectedDate, in: measured) {
                    NavigationLink(value: Route.group(selected.groupID)) {
                        VStack(alignment: .leading) {
                            Text("\(Format.dayAndTime.string(from: selected.date)) · \(selected.setupName)").font(.subheadline)
                            Text("Mean radius \(Format.millimeters(selected.meanRadius)) · ES \(Format.millimeters(selected.extremeSpread)) · \(Format.shots(selected.shots))")
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
                ForEach(Array(measured.suffix(5).reversed())) { p in
                    NavigationLink(value: Route.group(p.groupID)) {
                        HStack {
                            Text(Format.day.string(from: p.date))
                            Spacer()
                            Text(Format.millimeters(p.meanRadius)).monospacedDigit()
                        }
                        .font(.footnote)
                    }
                }
            }
        } header: {
            Text("Mean radius")
        } footer: {
            if let es = model.medianExtremeSpread {
                Text("Median of group results, each group counted once. Median extreme spread \(Format.millimeters(es)). Differences between setups are observations, not causes.")
            }
        }
    }

    private var scores: some View {
        Section("Score") {
            Chart(model.points.filter { $0.score != nil }) { p in
                BarMark(x: .value("Date", p.date, unit: .day), y: .value("Score", p.score ?? 0))
                    .foregroundStyle(Theme.accent)
            }
            .frame(height: 160)
            .accessibilityLabel("Scores by date")
            Text("Calculated scores only. Groups scored on other targets or rules are kept apart.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var distribution: some View {
        Section {
            if model.impacts.isEmpty {
                Text("Shot positions appear once groups are calibrated.").font(.footnote).foregroundStyle(.secondary)
            } else {
                let extent = model.distributionExtent
                Chart(model.impacts) { i in
                    PointMark(x: .value("Horizontal (mm)", i.x), y: .value("Vertical (mm)", i.y))
                        .symbolSize(18)
                        .foregroundStyle(Theme.mark.opacity(0.55))
                }
                .chartXScale(domain: -extent...extent)
                .chartYScale(domain: -extent...extent)
                .chartXAxisLabel("mm right of group center")
                .chartYAxisLabel("mm above")
                .aspectRatio(1, contentMode: .fit)
                .accessibilityLabel("Shot positions relative to each group's center, \(model.impacts.count) shots")
            }
        } header: {
            Text("Shot distribution")
        } footer: {
            Text("Each shot relative to its own group's center, on the same scale for every view. This shows spread, not a confidence region.")
        }
    }

    private func nearest(to date: Date?, in points: [TrendPoint]) -> TrendPoint? {
        guard let date else { return nil }
        return points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }
}
