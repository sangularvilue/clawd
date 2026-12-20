import Foundation

/// Where to look for holes, in target millimeters.
public enum SearchRegion: Hashable, Sendable {
    case disk(center: TargetPoint, radiusMM: Double)
    case rect(minX: Double, maxX: Double, minY: Double, maxY: Double)

    public func contains(_ p: TargetPoint) -> Bool {
        switch self {
        case .disk(let c, let r): p.distance(to: c) <= r
        case .rect(let x0, let x1, let y0, let y1): p.x >= x0 && p.x <= x1 && p.y >= y0 && p.y <= y1
        }
    }

    var bounds: (minX: Double, maxX: Double, minY: Double, maxY: Double) {
        switch self {
        case .disk(let c, let r): (c.x - r, c.x + r, c.y - r, c.y + r)
        case .rect(let x0, let x1, let y0, let y1): (x0, x1, y0, y1)
        }
    }
}

/// What a detector is asked to search: one calibrated photo, one hole size, one region.
public struct HoleSearch: Sendable {
    /// Original photo pixels to target millimeters.
    public var calibration: Homography
    /// Original photo pixels per pixel of the image handed to the detector.
    public var imageScale: Double
    /// The nominal hole: bullet or pellet diameter.
    public var holeDiameterMM: Double
    public var region: SearchRegion
    /// The printed design, when known. Without it the paper is assumed bare.
    public var design: TargetDesign?

    public init(calibration: Homography, imageScale: Double = 1, holeDiameterMM: Double, region: SearchRegion, design: TargetDesign? = nil) {
        self.calibration = calibration
        self.imageScale = imageScale
        self.holeDiameterMM = holeDiameterMM
        self.region = region
        self.design = design
    }

    /// The scoring rings of a printed template's bull and a margin, clear of the
    /// registration marks, scale bar and page edges.
    public static func template(_ t: PrintedTemplate, bull: Int = 0, calibration: Homography, imageScale: Double = 1,
                                holeDiameterMM: Double) -> HoleSearch {
        let c = t.bullCenters[min(max(bull, 0), t.bullCenters.count - 1)]
        let (w, h) = t.paper.size
        var radius = t.bull.rings.last!.outerRadiusMM + max(8, holeDiameterMM)
        radius = min(radius, c.x - 4, w - c.x - 4, c.y - 4, h - c.y - 4)
        for m in t.registrationMarks {
            radius = min(radius, hypot(m.x - c.x, m.y - c.y) - PrintedTemplate.markRingRadiusMM - 3)
        }
        radius = min(radius, abs(t.scaleBar.start.y - c.y) - 6)
        for other in t.bullCenters where other != c {
            radius = min(radius, hypot(other.x - c.x, other.y - c.y) / 2)
        }
        return HoleSearch(calibration: calibration, imageScale: imageScale, holeDiameterMM: holeDiameterMM,
                          region: .disk(center: .zero, radiusMM: radius), design: t.bull.design)
    }

    /// A plain sheet of known size calibrated from its corners, centered on the sheet.
    public static func sheet(widthMM: Double, heightMM: Double, calibration: Homography, imageScale: Double = 1,
                             holeDiameterMM: Double) -> HoleSearch {
        let inset = 6.0
        return HoleSearch(calibration: calibration, imageScale: imageScale, holeDiameterMM: holeDiameterMM,
                          region: .rect(minX: -widthMM / 2 + inset, maxX: widthMM / 2 - inset,
                                        minY: -heightMM / 2 + inset, maxY: heightMM / 2 - inset))
    }
}

/// A proposed hole. Never a confirmed shot: a person reviews it first.
public struct DetectedHole: Hashable, Sendable {
    /// Center in original photo pixels.
    public let image: ImagePoint
    public let target: TargetPoint
    /// Shots the hole appears to hold, judged from its area. More than one is always ambiguous.
    public let count: Int
    /// 0 to 1, from contrast, size and roundness. Not a calibrated probability.
    public let confidence: Double
    /// Diameter of a circle with the same area per shot.
    public let diameterMM: Double
    /// Mean departure from the expected paper or ink, as a fraction of the paper's brightness.
    public let contrast: Double
    /// Needs a person to decide: an overlap, an unusual size or shape, a faint or cut-off hole.
    /// Always `needsDecision(count:confidence:)`, so a stored proposal keeps its status.
    public let isAmbiguous: Bool
    public let note: String?

    public init(image: ImagePoint, target: TargetPoint, count: Int = 1, confidence: Double, diameterMM: Double,
                contrast: Double, isAmbiguous: Bool? = nil, note: String? = nil) {
        self.image = image
        self.target = target
        self.count = max(1, count)
        self.confidence = confidence
        self.diameterMM = diameterMM
        self.contrast = contrast
        self.isAmbiguous = isAmbiguous ?? Self.needsDecision(count: count, confidence: confidence)
        self.note = note
    }

    /// Confidence at or below which a proposal needs a person's decision.
    public static let decisionThreshold = 0.5

    /// More than one shot, or confidence at or below the threshold.
    public static func needsDecision(count: Int, confidence: Double?) -> Bool {
        count > 1 || (confidence ?? 1) <= decisionThreshold
    }
}

/// Anything that proposes holes: the classical detector below, or a trained model later.
public protocol HoleDetecting: Sendable {
    /// Stored with every analysis it proposes, so results can be traced and redone.
    var algorithm: String { get }
    var version: String { get }
    func detect(_ search: HoleSearch, in image: GrayImage) -> [DetectedHole]
}

/// Finds holes as compact patches that differ from what the paper should look like there.
///
/// The photo is resampled into target millimeters at a resolution set by the hole size.
/// Bare paper and ink each get a background level from local medians, so uneven light
/// and both tones are handled; ring lines, printed numbers and the edge of the black
/// are left out rather than guessed. A hole shows as a patch departing from its
/// background in either direction (dark backing behind white paper, light backing in
/// the black). Patches are kept by contrast, size, fill and width, counted by area,
/// and split only when the overlapping holes form separate lobes.
public struct ContrastHoleDetector: HoleDetecting {
    public let algorithm = "contrast-blob"
    public let version = "1"

    /// The weakest contrast worth proposing, as a fraction of the paper's brightness.
    public var minimumContrast = 0.07

    public init() {}

    public func detect(_ search: HoleSearch, in image: GrayImage) -> [DetectedHole] {
        guard search.holeDiameterMM > 0, search.imageScale > 0, let toImage = search.calibration.inverse else { return [] }
        let holeR = search.holeDiameterMM / 2
        let res = min(max(8 / holeR, 2), 8)            // grid pixels per millimeter
        let rPx = holeR * res
        let b = search.region.bounds
        let W = Int(((b.maxX - b.minX) * res).rounded(.up)), H = Int(((b.maxY - b.minY) * res).rounded(.up))
        guard W > 8, H > 8, W * H <= 6_000_000 else { return [] }
        let n = W * H
        let margin = max(0.35, 1.0 / res)
        let m = toImage.matrix

        func target(_ gx: Double, _ gy: Double) -> TargetPoint {
            TargetPoint(x: b.minX + gx / res, y: b.maxY - gy / res)
        }

        // 1. Resample into target space. Tone: 0 outside, 1 paper, 2 ink, 3 mixed.
        var lum = [Float](repeating: 0, count: n)
        var tone = [UInt8](repeating: 0, count: n)
        for j in 0..<H {
            for i in 0..<W {
                let t = target(Double(i) + 0.5, Double(j) + 0.5)
                guard search.region.contains(t) else { continue }
                let w = m[6] * t.x + m[7] * t.y + m[8]
                guard abs(w) > 1e-12 else { continue }
                let ix = (m[0] * t.x + m[1] * t.y + m[2]) / w / search.imageScale
                let iy = (m[3] * t.x + m[4] * t.y + m[5]) / w / search.imageScale
                guard let v = image.sample(ix, iy) else { continue }
                let k = j * W + i
                lum[k] = v
                switch search.design?.tone(at: t, margin: margin) ?? .paper {
                case .paper: tone[k] = 1
                case .ink: tone[k] = 2
                case .mixed: tone[k] = 3
                }
            }
        }

        // Without a known design, find inked areas from the photo: a median over a window
        // three holes wide keeps the edges of large dark areas but drops holes and lines.
        if search.design == nil {
            Self.inferTones(&tone, lum, W, H, rPx: rPx, margin: margin * res)
            Self.maskThinLines(&tone, lum, W, H)
        }
        // 2. Background per tone: medians over cells, interpolated between cell centers.
        let cell = max(16, Int((12 * rPx).rounded()))
        let cw = (W + cell - 1) / cell, ch = (H + cell - 1) / cell
        var paperCells = [Float?](repeating: nil, count: cw * ch)
        var inkCells = [Float?](repeating: nil, count: cw * ch)
        let minSamples = max(30, cell * cell / 25)
        for cy in 0..<ch {
            for cx in 0..<cw {
                var paper: [Float] = [], ink: [Float] = []
                for j in (cy * cell)..<min(H, (cy + 1) * cell) {
                    for i in (cx * cell)..<min(W, (cx + 1) * cell) {
                        let k = j * W + i
                        if tone[k] == 1 { paper.append(lum[k]) } else if tone[k] == 2 { ink.append(lum[k]) }
                    }
                }
                if paper.count >= minSamples { paperCells[cy * cw + cx] = paper.median() }
                if ink.count >= minSamples { inkCells[cy * cw + cx] = ink.median() }
            }
        }
        let paperGrid = Self.filled(paperCells, cw, ch)
        let inkGrid = Self.filled(inkCells, cw, ch)
        func interpolate(_ grid: [Float]?, _ i: Int, _ j: Int) -> Float? {
            guard let grid else { return nil }
            let fx = min(max((Double(i) + 0.5) / Double(cell) - 0.5, 0), Double(cw - 1))
            let fy = min(max((Double(j) + 0.5) / Double(cell) - 0.5, 0), Double(ch - 1))
            let x0 = Int(fx), y0 = Int(fy), x1 = min(x0 + 1, cw - 1), y1 = min(y0 + 1, ch - 1)
            let tx = Float(fx - Double(x0)), ty = Float(fy - Double(y0))
            let top = grid[y0 * cw + x0] * (1 - tx) + grid[y0 * cw + x1] * tx
            let bottom = grid[y1 * cw + x0] * (1 - tx) + grid[y1 * cw + x1] * tx
            return top * (1 - ty) + bottom * ty
        }

        // 3. Departure from the expected tone, relative to the paper's brightness.
        var dev = [Float](repeating: 0, count: n)
        var valid = [Bool](repeating: false, count: n)
        for j in 0..<H {
            for i in 0..<W {
                let k = j * W + i
                guard tone[k] == 1 || tone[k] == 2 else { continue }
                let paper = interpolate(paperGrid, i, j) ?? 1
                guard let expected = tone[k] == 1 ? paper : interpolate(inkGrid, i, j) else { continue }
                dev[k] = abs(lum[k] - expected) / max(paper, 0.05)
                valid[k] = true
            }
        }

        // 4. Box mean of the departure over known pixels: a box inscribed in one hole.
        let h = max(2, Int((0.7 * rPx).rounded()))
        let boxArea = Double((2 * h + 1) * (2 * h + 1))
        let sums = Integral(width: W, height: H) { valid[$0] ? Double(dev[$0]) : 0 }
        let counts = Integral(width: W, height: H) { valid[$0] ? 1 : 0 }
        var resp = [Float](repeating: 0, count: n)
        var respOK = [Bool](repeating: false, count: n)
        var background: [Float] = []
        for j in 0..<H {
            for i in 0..<W {
                let k = j * W + i
                guard tone[k] != 0 else { continue }
                let c = counts.sum(i - h, j - h, i + h, j + h)
                guard c >= 0.4 * boxArea else { continue }
                resp[k] = Float(sums.sum(i - h, j - h, i + h, j + h) / c)
                respOK[k] = true
                if i % 2 == 0 && j % 2 == 0 { background.append(resp[k]) }
            }
        }
        guard let level = background.median() else { return [] }
        let mad = background.map { abs($0 - level) }.median() ?? 0
        let threshold = level + max(6 * 1.4826 * mad, Float(minimumContrast))

        // 5. Peaks, strongest first.
        var peaks: [Int] = []
        for j in 1..<(H - 1) {
            for i in 1..<(W - 1) {
                let k = j * W + i
                guard respOK[k], resp[k] >= threshold else { continue }
                var isMax = true
                for dj in -1...1 { for di in -1...1 where (di != 0 || dj != 0) && resp[k + dj * W + di] > resp[k] { isMax = false } }
                if isMax { peaks.append(k) }
            }
        }
        peaks.sort { resp[$0] > resp[$1] }

        // 6. Each peak's patch: connected pixels above half its contrast.
        var label = [Int32](repeating: -1, count: n)
        var patches: [Patch] = []
        let reach2 = (6 * rPx) * (6 * rPx)
        for p in peaks where label[p] < 0 {
            let id = Int32(patches.count)
            let peakContrast = resp[p] - level
            let half = level + peakContrast / 2
            let pi = p % W, pj = p / W
            var stack = [p]
            label[p] = id
            var pixels: [Int] = []
            var touchesEdge = false
            while let k = stack.popLast() {
                pixels.append(k)
                let i = k % W, j = k / W
                for (di, dj) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let x = i + di, y = j + dj
                    guard x >= 0, y >= 0, x < W, y < H else { touchesEdge = true; continue }
                    let q = y * W + x
                    if tone[q] == 0 || !respOK[q] { if tone[q] == 0 { touchesEdge = true }; continue }
                    guard label[q] < 0, resp[q] >= half else { continue }
                    let dx = Double(x - pi), dy = Double(y - pj)
                    guard dx * dx + dy * dy <= reach2 else { continue }
                    label[q] = id
                    stack.append(q)
                }
            }
            patches.append(Patch(pixels: pixels, peak: p, contrast: Double(peakContrast), half: half, touchesEdge: touchesEdge))
        }

        // 7. The area of one hole: the median of patches that look like single holes.
        let nominal = Double.pi * rPx * rPx
        let singles = patches.map { Double($0.pixels.count) }.filter { $0 >= 0.45 * nominal && $0 <= 1.35 * nominal }.sorted()
        var single = singles.count >= 3 ? singles[singles.count / 2] : nominal
        single = min(max(single, 0.5 * nominal), 1.4 * nominal)
        let singleRadius = (single / .pi).squareRoot()

        // The hole's own pixels: departures past a cut set per tone, since a hole shows
        // far more against bare paper than against ink. Ring-line and edge pixels inside
        // the hole are filled in from both sides, so they do not pull the center.
        let pad = Int(0.8 * rPx) + 2
        func mask(of patch: Patch, id: Int32) -> [Int] {
            var minX = W, maxX = 0, minY = H, maxY = 0
            for k in patch.pixels {
                minX = min(minX, k % W); maxX = max(maxX, k % W); minY = min(minY, k / W); maxY = max(maxY, k / W)
            }
            minX = max(0, minX - pad); maxX = min(W - 1, maxX + pad); minY = max(0, minY - pad); maxY = min(H - 1, maxY + pad)
            var paperDev: [Float] = [], inkDev: [Float] = []
            for j in minY...maxY {
                for i in minX...maxX {
                    let k = j * W + i
                    guard valid[k], label[k] < 0 || label[k] == id else { continue }
                    if tone[k] == 1 { paperDev.append(dev[k]) } else { inkDev.append(dev[k]) }
                }
            }
            func cut(_ values: [Float]) -> Float {
                guard values.count >= 8 else { return .infinity }
                let sorted = values.sorted()
                let high = sorted[Int(Double(sorted.count - 1) * 0.95)]
                return high - level >= Float(minimumContrast) ? level + (high - level) / 2 : .infinity
            }
            let cuts: [Float] = [.infinity, cut(paperDev), cut(inkDev), .infinity]
            let ww = maxX - minX + 1
            var inMask = [Bool](repeating: false, count: ww * (maxY - minY + 1))
            func local(_ k: Int) -> Int { (k / W - minY) * ww + (k % W - minX) }
            var stack = patch.pixels.filter { valid[$0] && dev[$0] >= cuts[Int(tone[$0])] }
            for k in stack { inMask[local(k)] = true }
            var members = stack
            while let k = stack.popLast() {
                let i = k % W, j = k / W
                for dj in -1...1 {
                    for di in -1...1 where di != 0 || dj != 0 {
                        let x = i + di, y = j + dj
                        guard x >= minX, x <= maxX, y >= minY, y <= maxY else { continue }
                        let q = y * W + x
                        guard !inMask[local(q)], valid[q], label[q] < 0 || label[q] == id, dev[q] >= cuts[Int(tone[q])] else { continue }
                        inMask[local(q)] = true
                        members.append(q)
                        stack.append(q)
                    }
                }
            }
            for _ in 0..<4 {
                var added: [Int] = []
                for j in minY...maxY {
                    for i in minX...maxX {
                        let k = j * W + i
                        guard tone[k] == 3, !inMask[local(k)] else { continue }
                        var around = 0
                        for dj in -1...1 {
                            for di in -1...1 where (di != 0 || dj != 0) && i + di >= minX && i + di <= maxX && j + dj >= minY && j + dj <= maxY {
                                if inMask[local(k + dj * W + di)] { around += 1 }
                            }
                        }
                        if around >= 3 { added.append(k) }
                    }
                }
                if added.isEmpty { break }
                for k in added { inMask[local(k)] = true }
                members += added
            }
            return members
        }

        // 8. Keep hole-like patches, count them, split separate lobes.
        var holes: [DetectedHole] = []
        for (index, patch) in patches.enumerated() {
            let area = Double(patch.pixels.count)
            let q = area / single
            guard q >= 0.35, q <= 12 else { continue }
            let shape = Self.shape(patch, W, resp, level)
            guard 4 * shape.minorVariance.squareRoot() >= 0.55 * 2 * singleRadius else { continue }
            // Most of a hole departs strongly; a band along a line or edge does not.
            let strong = patch.pixels.filter { valid[$0] && Double(dev[$0]) >= Double(level) + patch.contrast / 2 }.count
            let known = patch.pixels.filter { valid[$0] }.count
            let fill = known == 0 ? 0 : Double(strong) / Double(known)
            guard fill >= 0.45 else { continue }

            let k = max(1, Int(q.rounded()))
            var own = mask(of: patch, id: Int32(index))
            if own.count < 4 { own = patch.pixels }
            let points = own.map { (x: Double($0 % W) + 0.5, y: Double($0 / W) + 0.5) }
            let center = (x: points.map(\.x).reduce(0, +) / Double(points.count), y: points.map(\.y).reduce(0, +) / Double(points.count))
            let ownArea = Double(own.count)
            let snr = (patch.contrast + Double(level)) / Double(threshold)
            var confidence = min(max((snr - 1) / 1.5, 0), 1) * 0.5 + 0.5 * min(max((patch.contrast - minimumContrast) / 0.15, 0), 1)
            confidence *= min(max(1 - (abs(q / Double(k) - 1) - 0.25) / 0.5, 0), 1)
            confidence *= min(max((fill - 0.45) / 0.3, 0), 1) * 0.3 + 0.7
            if k == 1 { confidence *= min(max((shape.roundness - 0.4) / 0.4, 0), 1) }
            if patch.touchesEdge { confidence *= 0.5 }

            // Odd shapes and overlaps are capped at the decision threshold, so whether a
            // proposal needs a decision follows from its count and confidence alone.
            func hole(_ gx: Double, _ gy: Double, count: Int, confidence: Double, note: String?) -> DetectedHole? {
                let t = target(gx, gy)
                let w = m[6] * t.x + m[7] * t.y + m[8]
                guard abs(w) > 1e-12 else { return nil }
                let p = ImagePoint(x: (m[0] * t.x + m[1] * t.y + m[2]) / w, y: (m[3] * t.x + m[4] * t.y + m[5]) / w)
                let c = (confidence * 100).rounded() / 100
                let ambiguous = DetectedHole.needsDecision(count: count, confidence: c)
                return DetectedHole(image: p, target: t, count: count, confidence: c,
                                    diameterMM: 2 * (ownArea / Double(k) / .pi).squareRoot() / res,
                                    contrast: (patch.contrast * 1000).rounded() / 1000, isAmbiguous: ambiguous,
                                    note: ambiguous ? note ?? "Faint or irregular" : nil)
            }

            let ceiling = DetectedHole.decisionThreshold
            if k == 1 {
                let odd = q > 1.3 || q < 0.6
                let note: String? = q > 1.3 ? "Larger than one hole; may hold two shots"
                    : q < 0.6 ? "Smaller than expected" : patch.touchesEdge ? "At the edge of the search area" : nil
                if let d = hole(center.x, center.y, count: 1, confidence: odd ? min(confidence, ceiling) : confidence, note: note) {
                    holes.append(d)
                }
                continue
            }
            let capped = min(confidence, ceiling)
            let centers = Self.lobes(points, count: k)
            let inside = Set(own)
            var separate = centers.count == k
            for (a, c) in centers.enumerated() where separate {
                if !inside.contains(Int(c.y) * W + Int(c.x)) { separate = false }
                for other in centers[(a + 1)...] where hypot(c.x - other.x, c.y - other.y) < 1.1 * singleRadius { separate = false }
            }
            if separate {
                for c in centers {
                    if let d = hole(c.x, c.y, count: 1, confidence: capped, note: "One of \(k) overlapping holes") { holes.append(d) }
                }
            } else if let d = hole(center.x, center.y, count: k, confidence: capped,
                                   note: "About \(k) shots through one hole; positions not separable") {
                holes.append(d)
            }
        }
        return holes.sorted { ($0.target.y, -$0.target.x) > ($1.target.y, -$1.target.x) }
    }

    /// Marks dark areas larger than a few holes as ink, and a band around their edges as mixed.
    static func inferTones(_ tone: inout [UInt8], _ lum: [Float], _ W: Int, _ H: Int, rPx: Double, margin: Double) {
        let step = max(2, Int(rPx.rounded()))
        let reach = Int((3 * rPx).rounded())
        let cw = (W + step - 1) / step, ch = (H + step - 1) / step
        var coarse = [Float?](repeating: nil, count: cw * ch)
        for cy in 0..<ch {
            for cx in 0..<cw {
                let x = cx * step + step / 2, y = cy * step + step / 2
                var values: [Float] = []
                for j in stride(from: max(0, y - reach), through: min(H - 1, y + reach), by: step) {
                    for i in stride(from: max(0, x - reach), through: min(W - 1, x + reach), by: step) where tone[j * W + i] != 0 {
                        values.append(lum[j * W + i])
                    }
                }
                if values.count >= 9 { coarse[cy * cw + cx] = values.median() }
            }
        }
        let known = coarse.compactMap { $0 }.sorted()
        guard known.count >= 4 else { return }
        // A black bull can be a small part of a whole sheet, so ink is the darkest percent.
        let paper = known[Int(Double(known.count - 1) * 0.9)], ink = known[Int(Double(known.count - 1) * 0.01)]
        guard paper - ink >= 0.3 * paper else { return }
        let mid = (paper + ink) / 2
        var dark = [Bool](repeating: false, count: cw * ch)
        for i in coarse.indices { dark[i] = (coarse[i] ?? paper) < mid }
        let band = Int(((margin + rPx / 2) / Double(step)).rounded(.up))
        for j in 0..<H {
            for i in 0..<W {
                let k = j * W + i
                guard tone[k] != 0 else { continue }
                let cx = min(i / step, cw - 1), cy = min(j / step, ch - 1)
                let here = dark[cy * cw + cx]
                var edge = false
                for dy in -band...band where !edge {
                    for dx in -band...band {
                        let x = cx + dx, y = cy + dy
                        if x >= 0, y >= 0, x < cw, y < ch, dark[y * cw + x] != here { edge = true; break }
                    }
                }
                tone[k] = edge ? 3 : (here ? 2 : 1)
            }
        }
    }

    /// Marks printed lines and lettering, which a 5 × 5 median removes and a hole does not.
    static func maskThinLines(_ tone: inout [UInt8], _ lum: [Float], _ W: Int, _ H: Int) {
        var window = [Float](repeating: 0, count: 25)
        var thin: [Int] = []
        for j in 2..<(H - 2) {
            for i in 2..<(W - 2) {
                let k = j * W + i
                guard tone[k] == 1 || tone[k] == 2 else { continue }
                var n = 0
                for dj in -2...2 { for di in -2...2 { window[n] = lum[k + dj * W + di]; n += 1 } }
                window.sort()
                if abs(lum[k] - window[12]) > 0.12 { thin.append(k) }
            }
        }
        // Widen by a pixel to cover the blur on either side of a line.
        for k in thin {
            for dj in -1...1 {
                for di in -1...1 {
                    let q = k + dj * W + di
                    if tone[q] == 1 || tone[q] == 2 { tone[q] = 3 }
                }
            }
        }
    }

    struct Patch {
        let pixels: [Int]
        let peak: Int
        let contrast: Double
        let half: Float
        let touchesEdge: Bool
    }

    /// Weighted center (pixel centers at +0.5), and the spread of the patch's pixels.
    static func shape(_ patch: Patch, _ W: Int, _ resp: [Float], _ level: Float) -> (cx: Double, cy: Double, minorVariance: Double, roundness: Double) {
        var sw = 0.0, sx = 0.0, sy = 0.0
        var mx = 0.0, my = 0.0
        for k in patch.pixels {
            let x = Double(k % W) + 0.5, y = Double(k / W) + 0.5
            let w = max(Double(resp[k] - patch.half), 0) + 1e-6
            sw += w; sx += w * x; sy += w * y
            mx += x; my += y
        }
        let count = Double(patch.pixels.count)
        mx /= count; my /= count
        var xx = 0.0, yy = 0.0, xy = 0.0
        for k in patch.pixels {
            let dx = Double(k % W) + 0.5 - mx, dy = Double(k / W) + 0.5 - my
            xx += dx * dx; yy += dy * dy; xy += dx * dy
        }
        xx /= count; yy /= count; xy /= count
        let tr = xx + yy, det = xx * yy - xy * xy
        let disc = max(tr * tr / 4 - det, 0).squareRoot()
        let major = tr / 2 + disc, minor = max(tr / 2 - disc, 0)
        return (sx / sw, sy / sw, minor + 1.0 / 12, major > 0 ? minor / major : 1)
    }

    /// Centers of `count` lobes by k-means, started along the long axis of the points.
    static func lobes(_ pts: [(x: Double, y: Double)], count k: Int) -> [(x: Double, y: Double)] {
        let n = Double(pts.count)
        let mx = pts.map(\.x).reduce(0, +) / n, my = pts.map(\.y).reduce(0, +) / n
        var xx = 0.0, yy = 0.0, xy = 0.0
        for p in pts { xx += (p.x - mx) * (p.x - mx); yy += (p.y - my) * (p.y - my); xy += (p.x - mx) * (p.y - my) }
        let angle = 0.5 * atan2(2 * xy, xx - yy)
        let ax = cos(angle), ay = sin(angle)
        let projected = pts.map { ($0.x - mx) * ax + ($0.y - my) * ay }.sorted()
        var centers: [(x: Double, y: Double)] = (0..<k).map { i in
            let t = projected[min(projected.count - 1, Int((Double(i) + 0.5) / Double(k) * Double(projected.count)))]
            return (mx + t * ax, my + t * ay)
        }
        for _ in 0..<15 {
            var sums = [(x: Double, y: Double, n: Double)](repeating: (0, 0, 0), count: k)
            for p in pts {
                var best = 0, bestD = Double.infinity
                for (i, c) in centers.enumerated() {
                    let d = (p.x - c.x) * (p.x - c.x) + (p.y - c.y) * (p.y - c.y)
                    if d < bestD { bestD = d; best = i }
                }
                sums[best].x += p.x; sums[best].y += p.y; sums[best].n += 1
            }
            for i in 0..<k where sums[i].n > 0 { centers[i] = (sums[i].x / sums[i].n, sums[i].y / sums[i].n) }
        }
        return centers
    }

    /// Fills cells without enough samples from their neighbors. Nil if no cell has any.
    static func filled(_ cells: [Float?], _ cw: Int, _ ch: Int) -> [Float]? {
        guard cells.contains(where: { $0 != nil }) else { return nil }
        var grid = cells
        while grid.contains(where: { $0 == nil }) {
            var next = grid
            for y in 0..<ch {
                for x in 0..<cw where grid[y * cw + x] == nil {
                    var total: Float = 0
                    var count = 0
                    let neighbors: [(Int, Int)] = [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)]
                    for (nx, ny) in neighbors where nx >= 0 && ny >= 0 && nx < cw && ny < ch {
                        if let v = grid[ny * cw + nx] { total += v; count += 1 }
                    }
                    if count > 0 { next[y * cw + x] = total / Float(count) }
                }
            }
            grid = next
        }
        return grid.map { $0! }
    }
}
