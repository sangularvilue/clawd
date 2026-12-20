import Foundation
import Testing
@testable import CentroidMeasure

private func close(_ a: Double?, _ b: Double, _ tolerance: Double = 1e-9) -> Bool {
    guard let a else { return false }
    return abs(a - b) <= tolerance
}

@Suite("Group metrics")
struct GroupMetricsTests {
    @Test("(−3, 0) and (3, 0) mm: center (0, 0), mean radius 3 mm, extreme spread 6 mm")
    func specFixture() {
        let m = GroupMetrics(impacts: [TargetPoint(x: -3, y: 0), TargetPoint(x: 3, y: 0)])
        #expect(m.center == TargetPoint(x: 0, y: 0))
        #expect(close(m.meanRadius, 3))
        #expect(close(m.extremeSpread, 6))
        #expect(close(m.horizontalSD, 18.0.squareRoot()))
        #expect(close(m.verticalSD, 0))
        #expect(m.centerOffset == TargetPoint(x: 0, y: 0))
    }

    @Test("A single mark locates a center but establishes no spread")
    func singleMark() {
        let m = GroupMetrics(impacts: [TargetPoint(x: 4, y: -2)], reference: TargetPoint(x: 1, y: 1))
        #expect(m.center == TargetPoint(x: 4, y: -2))
        #expect(m.centerOffset == TargetPoint(x: 3, y: -3))
        #expect(m.meanRadius == nil)
        #expect(m.extremeSpread == nil)
        #expect(m.horizontalSD == nil)
        #expect(m.verticalSD == nil)
        #expect(!m.establishesRepeatability)
    }

    @Test("No impacts gives no measurements")
    func empty() {
        let m = GroupMetrics(impacts: [])
        #expect(m.count == 0)
        #expect(m.center == nil)
    }

    @Test("Sample standard deviation uses n − 1 and outliers are kept")
    func sampleSD() {
        let pts = [(0.0, 0.0), (2, 0), (4, 0), (100, 0)].map { TargetPoint(x: $0.0, y: $0.1) }
        let m = GroupMetrics(impacts: pts)
        let mean = 106.0 / 4
        let ss = pts.map { ($0.x - mean) * ($0.x - mean) }.reduce(0, +)
        #expect(close(m.horizontalSD, (ss / 3).squareRoot()))
        #expect(close(m.extremeSpread, 100))
        #expect(m.count == 4)
    }

    @Test("Angular conversion for display")
    func angular() {
        let d = ShootingDistance(100, .meters)!
        #expect(close(AngularSize.mil(millimeters: 100, at: d), 0.99999966666, 1e-6))
        #expect(close(AngularSize.moa(millimeters: 29.0888, at: d), 1.0, 1e-3))
    }
}

@Suite("Distance")
struct DistanceTests {
    @Test("10 yd stays distinct from 10 m and keeps its original entry")
    func yardsAreNotMeters() {
        let yards = ShootingDistance(10, .yards)!
        let meters = ShootingDistance(10, .meters)!
        #expect(yards != meters)
        #expect(yards.comparisonKey != meters.comparisonKey)
        #expect(yards.label == "10 yd")
        #expect(close(yards.meters, 9.144))
    }

    @Test("Equal physical distances in different units compare together")
    func sameDistance() {
        #expect(ShootingDistance(10, .yards)!.comparisonKey == ShootingDistance(30, .feet)!.comparisonKey)
    }

    @Test("Zero, negative and non-finite distances are not distances")
    func invalid() {
        #expect(ShootingDistance(0, .meters) == nil)
        #expect(ShootingDistance(-5, .yards) == nil)
        #expect(ShootingDistance(.nan, .meters) == nil)
    }

    @Test("An unknown distance never matches a distance-specific series")
    func unknownNeverMatches() {
        let unknown: ShootingDistance? = nil
        #expect(!unknown.matches(ShootingDistance(10, .meters)!))
    }
}

@Suite("Calibration")
struct CalibrationTests {
    /// A synthetic camera: the true mapping from target millimeters to photo pixels.
    let camera = Homography(matrix: [3.1, 0.4, 1500, -0.25, -2.9, 2100, 0.00012, -0.00008, 1])!

    func photograph(_ p: TargetPoint) -> ImagePoint {
        let q = camera.apply(ImagePoint(x: p.x, y: p.y))!
        return ImagePoint(x: q.x, y: q.y)
    }

    @Test("Four correspondences recover a projective transform, and it inverts")
    func roundTrip() throws {
        let targets = [TargetPoint(x: -90, y: 120), TargetPoint(x: 90, y: 120), TargetPoint(x: 90, y: -120), TargetPoint(x: -90, y: -120)]
        let h = try #require(Homography(from: targets.map(photograph), to: targets))
        let probe = TargetPoint(x: 13.5, y: -42.25)
        let back = try #require(h.apply(photograph(probe)))
        #expect(back.distance(to: probe) < 1e-6)
        let pixel = try #require(h.project(probe))
        let expected = photograph(probe)
        #expect(abs(pixel.x - expected.x) < 1e-6 && abs(pixel.y - expected.y) < 1e-6)
    }

    @Test("Collinear points give no calibration")
    func degenerate() {
        let pts = [ImagePoint(x: 0, y: 0), ImagePoint(x: 1, y: 1), ImagePoint(x: 2, y: 2), ImagePoint(x: 3, y: 3)]
        #expect(Homography(from: pts, to: pts.map { TargetPoint(x: $0.x, y: $0.y) }) == nil)
    }

    @Test("A printed template calibrates from its registration marks; page edges expose printer scaling")
    func templateScaleCheck() throws {
        let template = PrintedTemplate.letterSingleBull
        let (w, h) = template.paper.size
        let pageCorners = [(0.0, 0.0), (w, 0), (w, h), (0, h)].map {
            photograph(template.targetPoint(.init(x: $0.0, y: $0.1), bull: 0))
        }
        func marks(printedAt scale: Double) -> [ImagePoint] {
            // A printer that shrinks everything it draws around the page center.
            template.registrationMarks.map { p in
                photograph(template.targetPoint(.init(x: w / 2 + (p.x - w / 2) * scale, y: h / 2 + (p.y - h / 2) * scale), bull: 0))
            }
        }

        let trueMarks = marks(printedAt: 1)
        let calibration = try #require(template.calibration(markPixels: trueMarks, bull: 0))
        let bull = try #require(calibration.apply(photograph(TargetPoint(x: 0, y: 0))))
        #expect(bull.magnitude < 1e-6)
        let atScale = try #require(template.printScale(markPixels: trueMarks, pageCornerPixels: pageCorners))
        #expect(atScale.agrees)

        let shrunk = try #require(template.printScale(markPixels: marks(printedAt: 0.97), pageCornerPixels: pageCorners))
        #expect(!shrunk.agrees)
        #expect(abs(shrunk.ratio - 0.97) < 1e-6)
    }

    @Test("Template codes carry no personal or equipment identifiers")
    func templateCodes() throws {
        for t in PrintedTemplate.catalog {
            #expect(t.code.allSatisfy { $0.isUppercase || $0.isNumber || $0 == "-" })
            let encoded = try JSONEncoder().encode(t)
            let decoded = try JSONDecoder().decode(PrintedTemplate.self, from: encoded)
            #expect(decoded == t)
        }
    }
}

@Suite("Scoring")
struct ScoringTests {
    let target = PrintedTemplate.tenRing

    @Test("Edge gauging: a hole touching the line scores the higher ring")
    func edgeGauging() {
        // The 10 ring's line is at 5 mm. A 5.6 mm hole centered at 7.5 mm reaches 4.7 mm.
        let s = Scorer.score(.hit(TargetPoint(x: 7.5, y: 0)), holeDiameterMM: 5.6, target: target, rule: .edgeV1)
        #expect(s.value == 10)
        let c = Scorer.score(.hit(TargetPoint(x: 7.5, y: 0)), holeDiameterMM: 5.6, target: target, rule: .centerV1)
        #expect(c.value == 9)
    }

    @Test("Holes near a ring line are flagged, not silently decided")
    func ambiguity() {
        let s = Scorer.score(.hit(TargetPoint(x: 0, y: 13.2)), holeDiameterMM: 0, target: target, rule: .centerV1)
        #expect(s.value == 8)
        #expect(s.isAmbiguous)
    }

    @Test("Totals mark unresolved shots and count X and misses")
    func totals() {
        let marks: [ScoringMark] = [.hit(TargetPoint(x: 1, y: 1)), .hit(TargetPoint(x: 0, y: 30)), .miss, .unresolved]
        let s = Scorer.score(marks, holeDiameterMM: 5.6, target: target, rule: .edgeV1)
        #expect(s.total == 10 + 7)
        #expect(s.xCount == 1)
        #expect(s.misses == 1)
        #expect(s.unresolved == 1)
        #expect(!s.isComplete)
        #expect(s.targetCode == "C10" && s.ruleID == "edge" && s.ruleVersion == 1)
    }

    @Test("Outside every ring scores zero")
    func outside() {
        #expect(Scorer.score(.hit(TargetPoint(x: 200, y: 0)), holeDiameterMM: 5.6, target: target, rule: .edgeV1).value == 0)
    }
}
