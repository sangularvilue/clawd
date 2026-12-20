import Foundation

/// A grayscale photo for analysis: 0 is black and 1 is white, rows from the top.
///
/// The app builds it from the upright original, usually downsampled. A point in the
/// original photo is this buffer's point times the scale the search is given, with
/// pixel (i, j) covering [i, i + 1) × [j, j + 1).
public struct GrayImage: Sendable {
    public let width: Int
    public let height: Int
    public var pixels: [Float]

    public init?(width: Int, height: Int, pixels: [Float]) {
        guard width > 0, height > 0, pixels.count == width * height else { return nil }
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    public init?(width: Int, height: Int, bytes: [UInt8]) {
        self.init(width: width, height: height, pixels: bytes.map { Float($0) / 255 })
    }

    public subscript(x: Int, y: Int) -> Float { pixels[y * width + x] }

    /// Bilinear sample at a continuous position. Nil outside the image.
    public func sample(_ x: Double, _ y: Double) -> Float? {
        let fx = x - 0.5, fy = y - 0.5
        guard fx >= -0.5, fy >= -0.5, fx <= Double(width) - 0.5, fy <= Double(height) - 0.5 else { return nil }
        let x0 = min(max(Int(fx.rounded(.down)), 0), width - 1)
        let y0 = min(max(Int(fy.rounded(.down)), 0), height - 1)
        let x1 = min(x0 + 1, width - 1), y1 = min(y0 + 1, height - 1)
        let tx = Float(min(max(fx - Double(x0), 0), 1)), ty = Float(min(max(fy - Double(y0), 0), 1))
        let a = pixels[y0 * width + x0], b = pixels[y0 * width + x1]
        let c = pixels[y1 * width + x0], d = pixels[y1 * width + x1]
        return (a * (1 - tx) + b * tx) * (1 - ty) + (c * (1 - tx) + d * tx) * ty
    }

    /// Averages blocks of `factor` × `factor` pixels.
    public func downsampled(by factor: Int) -> GrayImage {
        guard factor > 1 else { return self }
        let w = max(1, width / factor), h = max(1, height / factor)
        var out = [Float](repeating: 0, count: w * h)
        let n = Float(factor * factor)
        for y in 0..<h {
            for x in 0..<w {
                var s: Float = 0
                for dy in 0..<factor {
                    let row = (y * factor + dy) * width + x * factor
                    for dx in 0..<factor { s += pixels[row + dx] }
                }
                out[y * w + x] = s / n
            }
        }
        return GrayImage(width: w, height: h, pixels: out)!
    }
}

/// Summed-area table for constant-time box sums.
struct Integral {
    let width: Int
    let height: Int
    private var table: [Double]

    init(width: Int, height: Int, value: (Int) -> Double) {
        self.width = width
        self.height = height
        var t = [Double](repeating: 0, count: (width + 1) * (height + 1))
        for y in 0..<height {
            var row = 0.0
            for x in 0..<width {
                row += value(y * width + x)
                t[(y + 1) * (width + 1) + x + 1] = t[y * (width + 1) + x + 1] + row
            }
        }
        table = t
    }

    /// Sum over x0...x1, y0...y1 inclusive, clipped to the image.
    func sum(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Double {
        let a = max(0, x0), b = max(0, y0), c = min(width - 1, x1), d = min(height - 1, y1)
        guard a <= c, b <= d else { return 0 }
        let w = width + 1
        return table[(d + 1) * w + c + 1] - table[b * w + c + 1] - table[(d + 1) * w + a] + table[b * w + a]
    }
}

extension Array where Element == Float {
    /// Median of the values; reorders a copy.
    func median() -> Float? {
        guard !isEmpty else { return nil }
        let s = sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
}
