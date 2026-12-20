import CentroidMeasure
import Foundation

/// A photo of a printed template rendered from its geometry: perspective, uneven light,
/// lens blur, sensor noise, and holes that show whatever is behind the paper.
/// Shared by the test targets; not part of any product.
public struct SyntheticPhoto: Sendable {
    public struct Hole: Sendable {
        public var center: TargetPoint
        public var diameterMM: Double
        public init(_ x: Double, _ y: Double, _ diameterMM: Double = 5.6) {
            center = TargetPoint(x: x, y: y)
            self.diameterMM = diameterMM
        }
    }

    public var template: PrintedTemplate = .letterSingleBull
    public var width = 800
    public var height = 1000
    /// Where the page's top-left, top-right, bottom-right and bottom-left corners (as
    /// printed) land in the photo.
    public var pageCorners = [ImagePoint(x: 70, y: 58), ImagePoint(x: 733, y: 84), ImagePoint(x: 758, y: 962), ImagePoint(x: 44, y: 941)]
    public var holes: [Hole] = []
    public var paper: Float = 0.92
    public var ink: Float = 0.07
    public var backing: Float = 0.3
    public var table: Float = 0.22
    /// Brightness lost from one corner of the photo to the other.
    public var lightFalloff: Float = 0.25
    public var noise: Float = 0.015
    public var seed: UInt64 = 7

    public init() {}

    /// Photo pixels to target millimeters, as perfectly placed marks would give.
    public var calibration: Homography {
        let (w, h) = template.paper.size
        let corners = [(0.0, 0.0), (w, 0.0), (w, h), (0.0, h)].map { template.targetPoint(.init(x: $0.0, y: $0.1), bull: 0) }
        return Homography(from: pageCorners, to: corners)!
    }

    /// The true centers of the registration marks in the photo, in the template's order.
    public var markPixels: [ImagePoint] {
        template.registrationMarks.map { calibration.project(template.targetPoint($0, bull: 0))! }
    }

    public func render() -> GrayImage {
        let (w, h) = template.paper.size
        let toPage = Homography(from: pageCorners, to: [TargetPoint(x: 0, y: 0), TargetPoint(x: w, y: 0),
                                                        TargetPoint(x: w, y: h), TargetPoint(x: 0, y: h)])!
        let scene = Scene(template: template, holes: holes, paper: paper, ink: ink, backing: backing, table: table)
        var rng = seed
        func gaussian() -> Float {
            func next() -> Double {
                rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
                return (Double(rng % 1_000_000) + 0.5) / 1_000_000
            }
            return Float((-2 * log(next())).squareRoot() * cos(2 * .pi * next()))
        }

        let m = toPage.matrix
        var raw = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                // One sample per pixel; the blur below stands in for the lens and demosaicing.
                let px = Double(x) + 0.5, py = Double(y) + 0.5
                let q = m[6] * px + m[7] * py + m[8]
                let s = scene.reflectance((m[0] * px + m[1] * py + m[2]) / q, (m[3] * px + m[4] * py + m[5]) / q)
                let light = 1 - lightFalloff * Float(0.6 * Double(x) / Double(width) + 0.4 * Double(y) / Double(height))
                raw[y * width + x] = s * light
            }
        }
        // Lens blur, then noise.
        var out = raw
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let k = y * width + x
                let row0 = raw[k - width - 1] + 2 * raw[k - width] + raw[k - width + 1]
                let row1 = raw[k - 1] + 2 * raw[k] + raw[k + 1]
                let row2 = raw[k + width - 1] + 2 * raw[k + width] + raw[k + width + 1]
                out[k] = (row0 + 2 * row1 + row2) / 16
            }
        }
        for i in out.indices { out[i] = min(max(out[i] + noise * gaussian(), 0), 1) }
        return GrayImage(width: width, height: height, pixels: out)!
    }
}

/// Everything printed on the page, flattened for fast lookups while rendering.
private struct Scene {
    let w: Double, h: Double
    let bullX: Double, bullY: Double
    let bullReach: Double
    let holes: [(x: Double, y: Double, r: Double)]
    let marks: [(x: Double, y: Double)]
    let bar: (x0: Double, x1: Double, y: Double)
    let words: [(x0: Double, baseline: Double, length: Double, glyph: Double)]
    let labels: [(x0: Double, x1: Double, y0: Double, y1: Double, light: Bool)]
    let lines: [(r: Double, half: Double, light: Bool)]
    let black: Double
    let paper: Float, ink: Float, backing: Float, table: Float

    init(template: PrintedTemplate, holes: [SyntheticPhoto.Hole], paper: Float, ink: Float, backing: Float, table: Float) {
        (w, h) = template.paper.size
        bullX = template.bullCenters[0].x
        bullY = template.bullCenters[0].y
        bullReach = template.bull.rings.last!.outerRadiusMM + 1
        self.holes = holes.map { ($0.center.x, $0.center.y, $0.diameterMM / 2) }
        marks = template.registrationMarks.map { ($0.x, $0.y) }
        let (a, b) = template.scaleBar
        bar = (a.x, b.x, a.y)
        words = [(20, 22, 52, 10), (20, 27, 75, 7), (w - 40, h - 18, 16, 8), (a.x, a.y + 5, 85, 7)].map {
            ($0.0, $0.1, $0.2, $0.3 * 25.4 / 72)
        }
        let design = template.bull.design
        labels = design.labels.map { label in
            let size = label.sizePt * 25.4 / 72
            return (label.origin.x, label.origin.x + 0.55 * size, label.origin.y, label.origin.y + 0.72 * size, label.light)
        }
        lines = design.lines.map { ($0.radiusMM, $0.widthMM / 2, $0.light) }
        black = design.blackRadiusMM ?? 0
        self.paper = paper; self.ink = ink; self.backing = backing; self.table = table
    }

    func reflectance(_ px: Double, _ py: Double) -> Float {
        guard px >= 0, py >= 0, px <= w, py <= h else {
            return table + 0.03 * Float(sin(px * 0.7) * cos(py * 0.5))
        }
        let tx = px - bullX, ty = bullY - py
        for (i, hole) in holes.enumerated() {
            let dx = tx - hole.x, dy = ty - hole.y
            let d2 = dx * dx + dy * dy
            if d2 > hole.r * hole.r * 1.2 { continue }
            if d2.squareRoot() <= hole.r * (1 + 0.05 * sin(5 * atan2(dy, dx) + Double(i))) { return backing }
        }
        let r = (tx * tx + ty * ty).squareRoot()
        if r <= bullReach {
            for label in labels where tx >= label.x0 && tx <= label.x1 && ty >= label.y0 && ty <= label.y1 {
                let stroke = tx - label.x0 < 0.3 || label.x1 - tx < 0.3 || ty - label.y0 < 0.3 || label.y1 - ty < 0.3
                    || abs(ty - (label.y0 + label.y1) / 2) < 0.15
                if stroke { return label.light ? paper : ink }
            }
            for line in lines where abs(r - line.r) <= line.half { return line.light ? paper : ink }
            return r < black ? ink : paper
        }
        if (px < 20 || px > w - 20) && (py < 20 || py > h - 20) {
            for mark in marks {
                let d = hypot(px - mark.x, py - mark.y)
                if d <= PrintedTemplate.markHoleRadiusMM { return paper }
                if d <= PrintedTemplate.markDiscRadiusMM { return ink }
                if abs(d - PrintedTemplate.markRingRadiusMM) <= 0.125 { return ink }
            }
        }
        if abs(py - bar.y) <= 3.2 {
            if abs(py - bar.y) <= 0.2, px >= bar.x0, px <= bar.x1 { return ink }
            for i in 0...10 {
                let x = bar.x0 + (bar.x1 - bar.x0) * Double(i) / 10
                if abs(px - x) <= 0.15, py <= bar.y, py >= bar.y - (i % 5 == 0 ? 3 : 1.8) { return ink }
            }
        }
        for word in words where px >= word.x0 && px <= word.x0 + word.length && py <= word.baseline && py >= word.baseline - 0.72 * word.glyph {
            if (px - word.x0).truncatingRemainder(dividingBy: word.glyph * 0.6) < 0.35 { return ink }
        }
        return paper
    }
}
