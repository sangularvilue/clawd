import Foundation
import Observation

public struct DistanceOption: Identifiable, Hashable, Sendable {
    public let distance: ShootingDistance
    public let groupCount: Int
    public var id: Int { distance.comparisonKey }
    public var label: String { distance.label }
}

/// One group in a chart. Tapping it reopens the group.
public struct TrendPoint: Identifiable, Hashable, Sendable {
    public let groupID: GroupID
    public let date: Date
    public let meanRadius: Double?
    public let extremeSpread: Double?
    public let score: Int?
    public let shots: Int
    public let setupName: String
    public var id: GroupID { groupID }
}

/// An impact relative to its own group's center, for the shot distribution.
public struct ImpactPoint: Identifiable, Hashable, Sendable {
    public let id: ObservationID
    public let groupID: GroupID
    public let x: Double
    public let y: Double
}

/// Filters are remembered between launches.
public struct AnalyticsFilters: Hashable, Codable, Sendable {
    public var distanceKey: Int?
    public var firearmID: FirearmID?
    public var combinationKey: String?
    /// A course of fire's storage key, such as "rapid". Nil compares every course of fire.
    public var fireTypeKey: String?

    public init(distanceKey: Int? = nil, firearmID: FirearmID? = nil, combinationKey: String? = nil, fireTypeKey: String? = nil) {
        self.distanceKey = distanceKey
        self.firearmID = firearmID
        self.combinationKey = combinationKey
        self.fireTypeKey = fireTypeKey
    }
}

/// Trends at one distance. Unknown distances never enter a series, and every exclusion is counted.
@MainActor
@Observable
public final class AnalyticsModel {
    public let app: AppModel
    public var filters: AnalyticsFilters

    public private(set) var distanceOptions: [DistanceOption] = []
    public private(set) var points: [TrendPoint] = []
    public private(set) var impacts: [ImpactPoint] = []
    public private(set) var excluded: FilteredGroups?
    /// Groups at this distance with fewer than two located shots: counted, not charted for spread.
    public private(set) var tooFewToMeasure = 0
    public private(set) var combinations: [(key: String, name: String)] = []
    /// Courses of fire recorded at this distance, for the fire filter.
    public private(set) var fireTypes: [(key: String, label: String)] = []

    public init(app: AppModel, filters: AnalyticsFilters = AnalyticsFilters()) {
        self.app = app
        self.filters = filters
    }

    public var selectedDistance: ShootingDistance? {
        distanceOptions.first { $0.id == filters.distanceKey }?.distance
    }

    public func refresh() {
        guard let all = app.read({ try $0.allGroups() }) else { return }
        var options: [Int: (ShootingDistance, Int)] = [:]
        for g in all { if let d = g.distance { options[d.comparisonKey, default: (d, 0)].1 += 1 } }
        distanceOptions = options.values.map { DistanceOption(distance: $0.0, groupCount: $0.1) }.sorted { $0.distance.meters < $1.distance.meters }
        if filters.distanceKey == nil || !options.keys.contains(filters.distanceKey!) {
            filters.distanceKey = distanceOptions.max { $0.groupCount < $1.groupCount }?.id
        }
        guard let distance = selectedDistance else {
            points = []; impacts = []; excluded = nil; tooFewToMeasure = 0; combinations = []; fireTypes = []
            return
        }
        var pool = all
        if let f = filters.firearmID { pool = pool.filter { $0.firearmID == f } }
        let revisions = Dictionary(uniqueKeysWithValues: ((app.read { try $0.allSetupHistories() } ?? []).flatMap(\.revisions)).map { ($0.id, $0) })

        // Combinations seen at this distance, for the setup filter.
        var seen: [String: String] = [:]
        for g in GroupFilter.at(distance, pool).included {
            if let r = g.setup.revisionID.flatMap({ revisions[$0] }) { seen[r.combinationKey] = seen[r.combinationKey] ?? r.name }
        }
        combinations = seen.map { (key: $0.key, name: $0.value) }.sorted { $0.name < $1.name }
        if let key = filters.combinationKey, seen[key] == nil { filters.combinationKey = nil }

        // Courses of fire seen at this distance, standard kinds first.
        let atDistance = GroupFilter.at(distance, pool).included
        let usedFire = Set(atDistance.compactMap(\.fireType))
        let customFire = usedFire.filter(\.isCustom).sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        fireTypes = (FireType.standard.filter(usedFire.contains) + customFire).map { (key: $0.storageKey, label: $0.label) }
        if let key = filters.fireTypeKey, !fireTypes.contains(where: { $0.key == key }) { filters.fireTypeKey = nil }

        var filtered = filters.combinationKey.map { GroupFilter.combination($0, at: distance, pool, revisions: revisions) }
            ?? GroupFilter.at(distance, pool)
        if let fire = filters.fireTypeKey.flatMap(FireType.init(storageKey:)) { filtered = GroupFilter.fireType(fire, filtered) }
        excluded = filtered

        var newPoints: [TrendPoint] = []
        var newImpacts: [ImpactPoint] = []
        var thin = 0
        for g in filtered.included {
            guard let card = app.read({ try $0.scorecard(g.id) }), card.analysis != nil else { continue }
            let m = card.evaluation.metrics
            if (m?.count ?? 0) < 2 { thin += 1 }
            newPoints.append(TrendPoint(
                groupID: g.id, date: g.startedAt, meanRadius: m?.meanRadius, extremeSpread: m?.extremeSpread,
                score: card.score?.isComplete == true ? card.score?.total : nil, shots: card.evaluation.confirmedShots,
                setupName: card.setup?.name ?? Format.setup(g.setup, revision: nil).text
            ))
            if let c = m?.center, (m?.count ?? 0) >= 2 {
                for o in card.observations where o.review == .confirmed && o.kind == .hit && o.count == 1 {
                    if let t = o.target { newImpacts.append(ImpactPoint(id: o.id, groupID: g.id, x: t.x - c.x, y: t.y - c.y)) }
                }
            }
        }
        points = newPoints.sorted { $0.date < $1.date }
        impacts = newImpacts
        tooFewToMeasure = thin
    }

    /// Median of group mean radii. Groups count equally regardless of shot count.
    public var medianMeanRadius: Double? { Self.median(points.compactMap(\.meanRadius)) }
    public var medianExtremeSpread: Double? { Self.median(points.compactMap(\.extremeSpread)) }

    /// "8 groups · 40 shots · 2 excluded".
    public var sampleSummary: String {
        var parts = [Format.groups(points.count), Format.shots(points.map(\.shots).reduce(0, +))]
        if let e = excluded, e.excluded > 0 { parts.append("\(e.excluded) excluded") }
        return parts.joined(separator: " · ")
    }

    /// Why groups are missing, one line per reason.
    public var exclusionNotes: [String] {
        guard let e = excluded else { return [] }
        var notes: [String] = []
        if e.excludedUnknownDistance > 0 { notes.append("\(Format.groups(e.excludedUnknownDistance)) with no recorded distance") }
        if e.excludedOtherDistance > 0 { notes.append("\(Format.groups(e.excludedOtherDistance)) at other distances or setups") }
        if e.excludedUnknownOrMixedSetup > 0 { notes.append("\(Format.groups(e.excludedUnknownOrMixedSetup)) with unknown or mixed setups") }
        if e.excludedUnknownFireType > 0 { notes.append("\(Format.groups(e.excludedUnknownFireType)) with no course of fire recorded") }
        if e.excludedOtherFireType > 0 { notes.append("\(Format.groups(e.excludedOtherFireType)) shot under another course of fire") }
        if tooFewToMeasure > 0 { notes.append("\(Format.groups(tooFewToMeasure)) with fewer than two located shots (no spread)") }
        return notes
    }

    /// Half-width of a square axis that fits every impact, so heat maps share a scale.
    public var distributionExtent: Double {
        let m = impacts.map { max(abs($0.x), abs($0.y)) }.max() ?? 10
        return max(10, (m * 1.1).rounded(.up))
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
}
