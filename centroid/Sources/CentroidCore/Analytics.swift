import CentroidMeasure
import Foundation

/// Groups kept by a filter, with what it left out, so charts can always show excluded counts.
public struct FilteredGroups: Hashable, Sendable {
    public let included: [ShotGroup]
    public let excludedUnknownDistance: Int
    public let excludedOtherDistance: Int
    public let excludedUnknownOrMixedSetup: Int
    /// Left out by a course-of-fire filter because none was recorded.
    public var excludedUnknownFireType = 0
    /// Left out by a course-of-fire filter because another was recorded.
    public var excludedOtherFireType = 0

    public var excluded: Int {
        excludedUnknownDistance + excludedOtherDistance + excludedUnknownOrMixedSetup + excludedUnknownFireType + excludedOtherFireType
    }
}

public enum GroupFilter {
    /// Groups at one distance. Groups with no recorded distance are never included.
    public static func at(_ distance: ShootingDistance, _ groups: [ShotGroup]) -> FilteredGroups {
        var included: [ShotGroup] = []
        var unknown = 0, other = 0
        for g in groups {
            guard let d = g.distance else { unknown += 1; continue }
            if d.comparisonKey == distance.comparisonKey { included.append(g) } else { other += 1 }
        }
        return FilteredGroups(included: included, excludedUnknownDistance: unknown, excludedOtherDistance: other, excludedUnknownOrMixedSetup: 0)
    }

    /// Groups shot with one exact combination of components, at one distance.
    /// Unknown and mixed setups are excluded and counted.
    public static func combination(_ key: String, at distance: ShootingDistance, _ groups: [ShotGroup], revisions: [SetupRevisionID: SetupRevision]) -> FilteredGroups {
        let byDistance = at(distance, groups)
        var included: [ShotGroup] = []
        var unknownSetup = 0, other = byDistance.excludedOtherDistance
        for g in byDistance.included {
            guard let id = g.setup.revisionID, let r = revisions[id] else { unknownSetup += 1; continue }
            if r.combinationKey == key { included.append(g) } else { other += 1 }
        }
        return FilteredGroups(included: included, excludedUnknownDistance: byDistance.excludedUnknownDistance, excludedOtherDistance: other, excludedUnknownOrMixedSetup: unknownSetup)
    }

    /// Narrows a filtered set to one course of fire. Groups with none recorded are
    /// counted apart from groups shot under another.
    public static func fireType(_ type: FireType, _ filtered: FilteredGroups) -> FilteredGroups {
        var result = filtered
        var included: [ShotGroup] = []
        for g in filtered.included {
            guard let t = g.fireType else { result.excludedUnknownFireType += 1; continue }
            if t == type { included.append(g) } else { result.excludedOtherFireType += 1 }
        }
        return FilteredGroups(
            included: included, excludedUnknownDistance: result.excludedUnknownDistance,
            excludedOtherDistance: result.excludedOtherDistance, excludedUnknownOrMixedSetup: result.excludedUnknownOrMixedSetup,
            excludedUnknownFireType: result.excludedUnknownFireType, excludedOtherFireType: result.excludedOtherFireType
        )
    }
}
