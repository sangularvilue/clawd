import Foundation
import Testing
@testable import CentroidMeasure
import CentroidTestSupport

/// .22 holes: two on bare paper, two in the black, one across the edge of the black,
/// one across a ring line, and an overlapping pair.
let mixedHoles: [SyntheticPhoto.Hole] = [
    .init(45, 12), .init(-33, -50),
    .init(4, 6), .init(-10, -9),
    .init(29 * cos(0.7), 29 * sin(0.7)),
    .init(53 * cos(3.5), 53 * sin(3.5)),
    .init(-60, 35), .init(-56.8, 36),
]

func detect(_ photo: SyntheticPhoto, diameter: Double = 5.6, image: GrayImage? = nil, scale: Double = 1) -> [DetectedHole] {
    // The calibration is in the rendered photo's pixels; `image` may be a downsampled copy.
    let search = HoleSearch.template(photo.template, calibration: photo.calibration, imageScale: scale, holeDiameterMM: diameter)
    return ContrastHoleDetector().detect(search, in: image ?? photo.render())
}

/// Detections farther than `tolerance` from every true hole.
func strays(_ found: [DetectedHole], _ truth: [SyntheticPhoto.Hole], tolerance: Double = 2.5) -> [DetectedHole] {
    found.filter { d in truth.allSatisfy { d.target.distance(to: $0.center) > tolerance } }
}

func nearest(_ found: [DetectedHole], to hole: SyntheticPhoto.Hole) -> DetectedHole? {
    found.min { $0.target.distance(to: hole.center) < $1.target.distance(to: hole.center) }
}

@Suite("Hole detection")
struct DetectionTests {
    @Test("Holes are found on bare paper, in the black, across its edge and across a ring line")
    func mixedTones() throws {
        var photo = SyntheticPhoto()
        photo.holes = mixedHoles
        let found = detect(photo)
        #expect(strays(found, photo.holes).isEmpty)
        #expect(found.map(\.count).reduce(0, +) == 8)
        for hole in mixedHoles.prefix(6) {
            let match = try #require(nearest(found, to: hole))
            #expect(match.target.distance(to: hole.center) < 0.3, "hole at \(hole.center)")
            #expect(match.count == 1)
            #expect(!match.isAmbiguous)
            #expect(match.confidence >= 0.6)
            #expect(abs(match.diameterMM - 5.6) < 0.8)
        }
        // The overlapping pair is split into its two lobes, and both need a person's look.
        let pair = found.filter { $0.target.distance(to: TargetPoint(x: -58.4, y: 35.5)) < 4 }
        #expect(pair.count == 2)
        #expect(pair.allSatisfy { $0.isAmbiguous && $0.confidence <= 0.5 })
        for hole in mixedHoles.suffix(2) {
            #expect(try #require(nearest(pair, to: hole)).target.distance(to: hole.center) < 0.8)
        }
        // Results map back onto the photo.
        for d in found {
            let back = try #require(photo.calibration.apply(d.image))
            #expect(back.distance(to: d.target) < 1e-6)
        }
    }

    @Test("On a light backing, holes in the black still show and nothing else is proposed")
    func lightBacking() throws {
        var photo = SyntheticPhoto()
        photo.backing = 0.86
        photo.holes = [.init(3, -5), .init(-12, 10), .init(40, -20)]
        let found = detect(photo)
        #expect(strays(found, photo.holes).isEmpty)
        for hole in photo.holes.prefix(2) {
            #expect(try #require(nearest(found, to: hole)).target.distance(to: hole.center) < 0.4)
        }
    }

    @Test("An unshot target under uneven light and heavy noise yields no holes")
    func noFalseHoles() {
        var photo = SyntheticPhoto()
        photo.lightFalloff = 0.45
        photo.noise = 0.035
        photo.seed = 99
        #expect(detect(photo).isEmpty)
    }

    @Test("Large holes are sized and placed from the caliber given")
    func largeCaliber() throws {
        var photo = SyntheticPhoto()
        photo.holes = [.init(30, 30, 9), .init(-5, 2, 9), .init(0, -45, 9)]
        let found = detect(photo, diameter: 9)
        #expect(found.count == 3)
        for hole in photo.holes {
            let match = try #require(nearest(found, to: hole))
            #expect(match.target.distance(to: hole.center) < 0.4)
            #expect(abs(match.diameterMM - 9) < 1.2)
        }
    }

    @Test("A downsampled photo gives the same holes, in original pixels")
    func downsampledInput() throws {
        var photo = SyntheticPhoto()
        photo.holes = Array(mixedHoles.prefix(6))
        let image = photo.render()
        let full = detect(photo, image: image)
        let half = detect(photo, image: image.downsampled(by: 2), scale: 2)
        #expect(half.count == full.count)
        for hole in photo.holes {
            let a = try #require(nearest(full, to: hole)), b = try #require(nearest(half, to: hole))
            #expect(b.target.distance(to: hole.center) < 0.5)
            #expect(hypot(a.image.x - b.image.x, a.image.y - b.image.y) < 2)
        }
    }

    @Test("Shots through one hole are flagged, not split into invented positions")
    func stackedHoles() throws {
        var photo = SyntheticPhoto()
        photo.holes = [.init(10, -40), .init(10.9, -40.3), .init(10.3, -39.2)]
        let found = detect(photo)
        #expect(found.count == 1)
        let hole = try #require(found.first)
        #expect(hole.isAmbiguous)
        #expect(hole.note != nil)
        #expect(hole.target.distance(to: TargetPoint(x: 10.4, y: -39.8)) < 1)
    }

    @Test("A sheet with no known design: inked areas are inferred, holes still found")
    func plainSheet() throws {
        var photo = SyntheticPhoto()
        photo.holes = mixedHoles
        let (w, h) = photo.template.paper.size
        let c = photo.template.bullCenters[0]
        // Sheet coordinates are centered on the page, so the bull sits off center.
        let offset = TargetPoint(x: c.x - w / 2, y: h / 2 - c.y)
        let corners = [TargetPoint(x: -w / 2, y: h / 2), TargetPoint(x: w / 2, y: h / 2), TargetPoint(x: w / 2, y: -h / 2), TargetPoint(x: -w / 2, y: -h / 2)]
        let calibration = try #require(Homography(from: photo.pageCorners, to: corners))
        let sheet = HoleSearch.sheet(widthMM: w, heightMM: h, calibration: calibration, holeDiameterMM: 5.6)
        #expect(sheet.design == nil)
        // The registration marks look exactly like holes, so this search stays clear of them.
        var search = sheet
        search.region = .disk(center: offset, radiusMM: 85)
        let found = ContrastHoleDetector().detect(search, in: photo.render())
        let shifted = photo.holes.map { SyntheticPhoto.Hole($0.center.x + offset.x, $0.center.y + offset.y) }
        #expect(strays(found, shifted).isEmpty)
        // Clear of the black's edge, every hole is placed as well as with the design known.
        for i in [0, 1, 2, 3, 5] {
            #expect(try #require(nearest(found, to: shifted[i])).target.distance(to: shifted[i].center) < 0.4, "hole \(i)")
        }
        #expect(found.map(\.count).reduce(0, +) >= 7)
    }
}

@Suite("Template location")
struct TemplateLocationTests {
    func expectMarks(_ match: TemplateMatch?, _ photo: SyntheticPhoto, tolerance: Double = 1.0) throws {
        let m = try #require(match)
        #expect(m.template == photo.template)
        for (found, truth) in zip(m.markPixels, photo.markPixels) {
            #expect(hypot(found.x - truth.x, found.y - truth.y) < tolerance, "mark \(found) vs \(truth)")
        }
    }

    @Test("The Letter template is found by its marks")
    func letter() throws {
        var photo = SyntheticPhoto()
        photo.holes = mixedHoles
        try expectMarks(TemplateLocator.locate(in: photo.render()), photo)
    }

    @Test("A4 is told apart from Letter by how the rings line up")
    func a4() throws {
        var photo = SyntheticPhoto()
        photo.template = .a4SingleBull
        photo.pageCorners = [ImagePoint(x: 95, y: 40), ImagePoint(x: 712, y: 62), ImagePoint(x: 738, y: 968), ImagePoint(x: 72, y: 950)]
        try expectMarks(TemplateLocator.locate(in: photo.render()), photo)
    }

    @Test("A page photographed upside down or sideways keeps its marks in printed order")
    func orientation() throws {
        var upsideDown = SyntheticPhoto()
        upsideDown.pageCorners = [ImagePoint(x: 758, y: 962), ImagePoint(x: 44, y: 941), ImagePoint(x: 70, y: 58), ImagePoint(x: 733, y: 84)]
        try expectMarks(TemplateLocator.locate(in: upsideDown.render()), upsideDown)

        var sideways = SyntheticPhoto()
        sideways.width = 1000
        sideways.height = 800
        sideways.pageCorners = [ImagePoint(x: 942, y: 70), ImagePoint(x: 925, y: 738), ImagePoint(x: 52, y: 752), ImagePoint(x: 66, y: 44)]
        try expectMarks(TemplateLocator.locate(in: sideways.render()), sideways)
    }

    @Test("Marks found in a downsampled photo are reported in original pixels")
    func downsampled() throws {
        let photo = SyntheticPhoto()
        try expectMarks(TemplateLocator.locate(in: photo.render().downsampled(by: 2), imageScale: 2), photo, tolerance: 2)
    }

    @Test("A photo without a template gives no match")
    func noTemplate() {
        var rng: UInt64 = 5
        let pixels: [Float] = (0..<(400 * 500)).map { i in
            rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
            let x = Float(i % 400), y = Float(i / 400)
            return 0.5 + 0.3 * sin(x / 37) * cos(y / 23) + Float(rng % 100) / 1000
        }
        #expect(TemplateLocator.locate(in: GrayImage(width: 400, height: 500, pixels: pixels)!) == nil)
    }

    @Test("From photo to proposed holes with no taps: marks, calibration, holes")
    func endToEnd() throws {
        var photo = SyntheticPhoto()
        photo.holes = mixedHoles
        let image = photo.render()
        let match = try #require(TemplateLocator.locate(in: image))
        let calibration = try #require(match.calibration)
        let search = HoleSearch.template(match.template, calibration: calibration, holeDiameterMM: 5.6)
        let found = ContrastHoleDetector().detect(search, in: image)
        #expect(strays(found, photo.holes).isEmpty)
        for hole in mixedHoles.prefix(6) {
            #expect(try #require(nearest(found, to: hole)).target.distance(to: hole.center) < 0.5)
        }
    }
}

@Suite("Printed design")
struct DesignTests {
    @Test("The design the detector expects matches the rings that are scored")
    func designMatchesRings() {
        let design = PrintedTemplate.tenRing.design
        #expect(design.blackRadiusMM == 29)
        #expect(design.tone(at: TargetPoint(x: 0, y: -15), margin: 0.4) == .ink)
        #expect(design.tone(at: TargetPoint(x: 0, y: -40), margin: 0.4) == .paper)
        #expect(design.tone(at: TargetPoint(x: 0, y: -45), margin: 0.4) == .mixed)   // ring 4's line
        #expect(design.tone(at: TargetPoint(x: 0, y: 29.2), margin: 0.4) == .mixed)  // edge of the black
        #expect(design.labels.count == 9)
        #expect(design.lines.filter(\.light).count == 4)   // rings 10, 9, 8 and the X ring
    }
}

/// Random sheets for measuring the detector rather than checking it. Run with
/// CENTROID_SWEEP=1; prints precision, recall and placement error.
@Suite struct DetectionSweep {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CENTROID_SWEEP"] != nil))
    func sweep() {
        var rng: UInt64 = 0xC0FFEE
        func uniform() -> Double {
            rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
            return Double(rng % 1_000_000) / 1_000_000
        }
        var truePos = 0, falsePos = 0, missed = 0, shots = 0
        var errors: [Double] = []
        var overlapsFlagged = 0, overlaps = 0
        for trial in 0..<24 {
            var photo = SyntheticPhoto()
            photo.seed = UInt64(trial + 1)
            photo.noise = Float(0.01 + 0.03 * uniform())
            photo.lightFalloff = Float(0.1 + 0.4 * uniform())
            photo.backing = Float([0.25, 0.35, 0.5, 0.86][trial % 4])
            let skew = 40 * uniform()
            photo.pageCorners = [ImagePoint(x: 60 + skew, y: 50), ImagePoint(x: 740, y: 60 + skew),
                                 ImagePoint(x: 760 - skew, y: 960), ImagePoint(x: 40, y: 950 - skew)]
            // A group of 5 to 10 shots around a random center, with a spread of 6 to 30 mm.
            let cx = 50 * (uniform() - 0.5), cy = 50 * (uniform() - 0.5), spread = 6 + 24 * uniform()
            let count = 5 + Int(uniform() * 6)
            photo.holes = (0..<count).map { _ in .init(cx + spread * (uniform() - 0.5), cy + spread * (uniform() - 0.5)) }
            let found = detect(photo)
            shots += count
            var used = Set<Int>()
            for hole in photo.holes {
                let crowded = photo.holes.contains { $0.center != hole.center && $0.center.distance(to: hole.center) < 5.6 }
                if crowded { overlaps += 1 }
                if let (i, d) = found.enumerated().map({ ($0.offset, $0.element.target.distance(to: hole.center)) }).min(by: { $0.1 < $1.1 }),
                   d < 2.8 {
                    used.insert(i)
                    if found[i].count == 1 && !crowded { errors.append(d) }
                    if found[i].count == 1 && !crowded && d > 0.5 {
                        print(String(format: "  far: backing %.2f at r=%.1f (%.1f, %.1f) err %.2f conf %.2f", photo.backing, hole.center.magnitude, hole.center.x, hole.center.y, d, found[i].confidence))
                    }
                    if crowded && found[i].isAmbiguous { overlapsFlagged += 1 }
                } else {
                    missed += 1
                    print(String(format: "  missed: backing %.2f at r=%.1f (%.1f, %.1f) crowded %@", photo.backing, hole.center.magnitude, hole.center.x, hole.center.y, crowded ? "yes" : "no"))
                }
            }
            truePos += used.count
            falsePos += found.indices.filter { !used.contains($0) && strays([found[$0]], photo.holes).count == 1 }.count
        }
        errors.sort()
        let p95 = errors.isEmpty ? 0 : errors[Int(Double(errors.count - 1) * 0.95)]
        print("shots \(shots) missed \(missed) detections matched \(truePos) false \(falsePos)")
        print(String(format: "isolated-hole error: median %.2f mm, 95th %.2f mm, max %.2f mm (n=%d)", errors[errors.count / 2], p95, errors.last ?? 0, errors.count))
        print("touching holes \(overlaps), flagged ambiguous \(overlapsFlagged)")
    }
}
