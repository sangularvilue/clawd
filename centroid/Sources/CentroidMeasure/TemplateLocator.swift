import Foundation

/// A printed template found in a photo by its four registration marks.
public struct TemplateMatch: Sendable {
    public let template: PrintedTemplate
    /// Original photo pixels of the marks, in the template's order: top-left, top-right,
    /// bottom-right and bottom-left as printed, whichever way the page was photographed.
    public let markPixels: [ImagePoint]
    /// Correlation between the photo and the printed design under this calibration, -1 to 1.
    public let agreement: Double

    public var calibration: Homography? { template.calibration(markPixels: markPixels, bull: 0) }
}

/// Finds the registration marks of a printed template and works out which template it
/// is and which way up the page is, by checking the printed design under each choice.
public enum TemplateLocator {
    /// Agreement needed to report a match. Lower means the design did not line up.
    public static let minimumAgreement = 0.6

    public static func locate(in image: GrayImage, imageScale: Double = 1,
                              templates: [PrintedTemplate] = PrintedTemplate.catalog) -> TemplateMatch? {
        let marks = candidates(in: image)
        guard marks.count >= 4, !templates.isEmpty else { return nil }

        // Every plausible quadrilateral of marks, each orientation, each template.
        struct Hypothesis { let points: [ImagePoint]; let template: PrintedTemplate; let coarse: Double }
        var hypotheses: [Hypothesis] = []
        let pool = Array(marks.prefix(10))
        let minQuadArea = 0.12 * Double(image.width * image.height)
        for a in 0..<pool.count {
            for b in (a + 1)..<pool.count {
                for c in (b + 1)..<pool.count {
                    for d in (c + 1)..<pool.count {
                        let four = [pool[a], pool[b], pool[c], pool[d]]
                        let areas = four.map(\.area)
                        guard areas.max()! <= 4 * areas.min()! else { continue }
                        guard let ordered = clockwise(four.map(\.center)), quadArea(ordered) >= minQuadArea else { continue }
                        for start in 0..<4 {
                            let points = (0..<4).map { ordered[(start + $0) % 4] }
                            for t in templates {
                                guard let h = t.calibration(markPixels: points, bull: 0), let inverse = h.inverse else { continue }
                                let score = agreement(image, inverse, t.bull.design, outer: t.bull.rings.last!.outerRadiusMM, fine: false)
                                if score > 0.3 { hypotheses.append(Hypothesis(points: points, template: t, coarse: score)) }
                            }
                        }
                    }
                }
            }
        }
        hypotheses.sort { $0.coarse > $1.coarse }

        var best: TemplateMatch?
        for hyp in hypotheses.prefix(8) {
            guard let h = hyp.template.calibration(markPixels: hyp.points, bull: 0), let inverse = h.inverse else { continue }
            let score = agreement(image, inverse, hyp.template.bull.design, outer: hyp.template.bull.rings.last!.outerRadiusMM, fine: true)
            if score >= minimumAgreement, score > (best?.agreement ?? -1) {
                let scaled = hyp.points.map { ImagePoint(x: $0.x * imageScale, y: $0.y * imageScale) }
                best = TemplateMatch(template: hyp.template, markPixels: scaled, agreement: (score * 1000).rounded() / 1000)
            }
        }
        return best
    }

    struct Candidate {
        let center: ImagePoint
        let area: Double
        let hollowness: Double
    }

    /// Dark, round, solid discs with a light center: what a registration mark looks like.
    static func candidates(in image: GrayImage) -> [Candidate] {
        let W = image.width, H = image.height, n = W * H
        let px = image.pixels
        let half = max(6, min(W, H) / 14)
        let sums = Integral(width: W, height: H) { Double(px[$0]) }
        var dark = [Bool](repeating: false, count: n)
        for j in 0..<H {
            for i in 0..<W {
                let spanX: Int = min(W - 1, i + half) - max(0, i - half) + 1
                let spanY: Int = min(H - 1, j + half) - max(0, j - half) + 1
                let mean: Double = sums.sum(i - half, j - half, i + half, j + half) / Double(spanX * spanY)
                dark[j * W + i] = Double(px[j * W + i]) < 0.6 * mean
            }
        }
        var seen = [Bool](repeating: false, count: n)
        var found: [Candidate] = []
        let maxArea = n / 150
        for start in 0..<n where dark[start] && !seen[start] {
            var stack = [start]
            seen[start] = true
            var pixels: [Int] = []
            while let k = stack.popLast() {
                pixels.append(k)
                if pixels.count > maxArea { break }
                let i = k % W, j = k / W
                for dj in -1...1 {
                    for di in -1...1 where di != 0 || dj != 0 {
                        let x = i + di, y = j + dj
                        guard x >= 0, y >= 0, x < W, y < H else { continue }
                        let q = y * W + x
                        if dark[q] && !seen[q] { seen[q] = true; stack.append(q) }
                    }
                }
            }
            // Mark whatever remains of an oversized component as seen.
            while let k = stack.popLast() {
                let i = k % W, j = k / W
                for dj in -1...1 {
                    for di in -1...1 where di != 0 || dj != 0 {
                        let x = i + di, y = j + dj
                        guard x >= 0, y >= 0, x < W, y < H else { continue }
                        let q = y * W + x
                        if dark[q] && !seen[q] { seen[q] = true; stack.append(q) }
                    }
                }
            }
            guard pixels.count >= 15, pixels.count <= maxArea, let c = disc(pixels, W, image) else { continue }
            found.append(c)
        }
        return found.sorted { $0.hollowness > $1.hollowness }
    }

    static func disc(_ pixels: [Int], _ W: Int, _ image: GrayImage) -> Candidate? {
        var minX = Int.max, maxX = Int.min, minY = Int.max, maxY = Int.min
        var sx = 0.0, sy = 0.0
        for k in pixels {
            let x = k % W, y = k / W
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            sx += Double(x) + 0.5; sy += Double(y) + 0.5
        }
        let bw = Double(maxX - minX + 1), bh = Double(maxY - minY + 1)
        let area = Double(pixels.count)
        guard max(bw, bh) / min(bw, bh) <= 2.5, min(bw, bh) >= 5 else { return nil }
        let fill = area / (bw * bh)
        guard fill >= 0.5, fill <= 0.92 else { return nil }
        let cx = sx / area, cy = sy / area
        let re = (area / .pi).squareRoot()

        // A light center inside a dark disc, with paper around it.
        func ring(_ radius: Double) -> [Float] {
            (0..<12).compactMap { a in
                let t = Double(a) * .pi / 6
                return image.sample(cx + radius * cos(t), cy + radius * sin(t))
            }
        }
        guard let center = image.sample(cx, cy), let disc = ring(0.65 * re).median(), let paper = ring(1.45 * re).median() else { return nil }
        let range = paper - disc
        guard range >= 0.15 else { return nil }
        let hollowness = Double((center - disc) / range)
        guard hollowness >= 0.2 else { return nil }

        // Refine the center with darkness weights over the disc and its hollow center.
        var wx = 0.0, wy = 0.0, ws = 0.0
        let reach = 1.25 * re
        for y in Int((cy - reach).rounded(.down))...Int((cy + reach).rounded(.up)) {
            for x in Int((cx - reach).rounded(.down))...Int((cx + reach).rounded(.up)) {
                guard x >= 0, y >= 0, x < image.width, y < image.height else { continue }
                let px = Double(x) + 0.5, py = Double(y) + 0.5
                guard hypot(px - cx, py - cy) <= reach else { continue }
                let w = max(0, Double(paper - image[x, y]))
                wx += w * px; wy += w * py; ws += w
            }
        }
        let refined = ws > 0 ? ImagePoint(x: wx / ws, y: wy / ws) : ImagePoint(x: cx, y: cy)
        return Candidate(center: refined, area: area, hollowness: hollowness)
    }

    /// Orders four points clockwise on screen from the one at the smallest angle, if they
    /// form a convex quadrilateral.
    static func clockwise(_ points: [ImagePoint]) -> [ImagePoint]? {
        let mx = points.map(\.x).reduce(0, +) / 4, my = points.map(\.y).reduce(0, +) / 4
        let sorted = points.sorted { atan2($0.y - my, $0.x - mx) < atan2($1.y - my, $1.x - mx) }
        var sign = 0.0
        for i in 0..<4 {
            let a = sorted[i], b = sorted[(i + 1) % 4], c = sorted[(i + 2) % 4]
            let cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
            if abs(cross) < 1e-9 { return nil }
            if sign == 0 { sign = cross } else if (cross > 0) != (sign > 0) { return nil }
        }
        return sorted
    }

    static func quadArea(_ p: [ImagePoint]) -> Double {
        var s = 0.0
        for i in 0..<4 { s += p[i].x * p[(i + 1) % 4].y - p[(i + 1) % 4].x * p[i].y }
        return abs(s) / 2
    }

    /// Correlation between the design's reflectance and the photo, sampled on rings
    /// around the bull. The fine pass concentrates samples at the edge of the black and
    /// on the ring lines, where a wrong template or orientation shows most.
    static func agreement(_ image: GrayImage, _ toImage: Homography, _ design: TargetDesign, outer: Double, fine: Bool) -> Double {
        var radii: [Double] = []
        if fine {
            let black = design.blackRadiusMM ?? 0
            var r = 1.0
            while r < black - 5 { radii.append(r); r += 1.5 }
            r = max(0.5, black - 5)
            while r <= black + 5 { radii.append(r); r += 0.2 }
            for line in design.lines where line.radiusMM > black + 5 {
                var d = -1.2
                while d <= 1.2 { radii.append(line.radiusMM + d); d += 0.15 }
            }
            r = black + 5
            while r <= outer + 4 { radii.append(r); r += 1.5 }
        } else {
            radii = stride(from: 2.0, through: outer + 4, by: 3).map { $0 }
        }
        let angles = fine ? 48 : 12
        let m = toImage.matrix
        var xs: [Double] = [], ys: [Double] = []
        var tried = 0
        for r in radii {
            for a in 0..<angles {
                let t = Double(a) * 2 * .pi / Double(angles) + (fine ? 0 : 0.13)
                let p = TargetPoint(x: r * cos(t), y: r * sin(t))
                guard let expected = design.reflectance(at: p) else { continue }
                tried += 1
                let w = m[6] * p.x + m[7] * p.y + m[8]
                guard abs(w) > 1e-12 else { continue }
                guard let v = image.sample((m[0] * p.x + m[1] * p.y + m[2]) / w, (m[3] * p.x + m[4] * p.y + m[5]) / w) else { continue }
                xs.append(expected)
                ys.append(Double(v))
            }
        }
        guard xs.count >= 20, Double(xs.count) >= 0.7 * Double(tried) else { return -1 }
        let n = Double(xs.count)
        let mx = xs.reduce(0, +) / n, my = ys.reduce(0, +) / n
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for i in 0..<xs.count {
            sxy += (xs[i] - mx) * (ys[i] - my); sxx += (xs[i] - mx) * (xs[i] - mx); syy += (ys[i] - my) * (ys[i] - my)
        }
        guard sxx > 0, syy > 0 else { return -1 }
        return sxy / (sxx * syy).squareRoot()
    }
}
