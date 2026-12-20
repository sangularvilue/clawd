import Foundation

/// A position on the target in millimeters, relative to the selected reference
/// center. Positive x is right and positive y is up, as the shooter sees the paper.
public struct TargetPoint: Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = TargetPoint(x: 0, y: 0)

    public func distance(to other: TargetPoint) -> Double {
        hypot(x - other.x, y - other.y)
    }

    public var magnitude: Double { hypot(x, y) }

    public static func - (lhs: TargetPoint, rhs: TargetPoint) -> TargetPoint {
        TargetPoint(x: lhs.x - rhs.x, y: lhs.y - rhs.y)
    }

    public static func + (lhs: TargetPoint, rhs: TargetPoint) -> TargetPoint {
        TargetPoint(x: lhs.x + rhs.x, y: lhs.y + rhs.y)
    }
}

/// A position in a source photograph, in pixels of the original file.
/// Positive x is right and positive y is down, as image formats store them.
/// Annotations are kept in these coordinates whether or not the photo is calibrated.
public struct ImagePoint: Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// A projective transform from image pixels to target millimeters.
///
/// Built from four correspondences: the registration marks of a printed template,
/// or page corners the user placed by hand on a sheet of known size. The inverse is
/// kept so marks edited on the paper can be drawn back onto the original photo.
public struct Homography: Hashable, Codable, Sendable {
    /// Row-major 3x3 matrix, normalized so the last element is 1.
    public let matrix: [Double]

    public init?(matrix: [Double]) {
        guard matrix.count == 9, matrix.allSatisfy(\.isFinite), abs(matrix[8]) > 1e-12 else { return nil }
        self.matrix = matrix.map { $0 / matrix[8] }
    }

    /// Solves for the transform that maps each image point to its target point.
    /// Returns nil when the points are degenerate, for example three on one line.
    public init?(from image: [ImagePoint], to target: [TargetPoint]) {
        guard image.count == 4, target.count == 4 else { return nil }
        // Unknowns h0...h7 with h8 = 1.
        var a = [[Double]]()
        var b = [Double]()
        for (p, q) in zip(image, target) {
            a.append([p.x, p.y, 1, 0, 0, 0, -p.x * q.x, -p.y * q.x])
            b.append(q.x)
            a.append([0, 0, 0, p.x, p.y, 1, -p.x * q.y, -p.y * q.y])
            b.append(q.y)
        }
        guard let h = LinearSolver.solve(a, b) else { return nil }
        self.init(matrix: h + [1])
    }

    public func apply(_ p: ImagePoint) -> TargetPoint? {
        let m = matrix
        let w = m[6] * p.x + m[7] * p.y + m[8]
        guard abs(w) > 1e-12 else { return nil }
        return TargetPoint(
            x: (m[0] * p.x + m[1] * p.y + m[2]) / w,
            y: (m[3] * p.x + m[4] * p.y + m[5]) / w
        )
    }

    public var inverse: Homography? {
        let m = matrix
        let det = m[0] * (m[4] * m[8] - m[5] * m[7])
            - m[1] * (m[3] * m[8] - m[5] * m[6])
            + m[2] * (m[3] * m[7] - m[4] * m[6])
        guard abs(det) > 1e-15 else { return nil }
        let inv = [
            (m[4] * m[8] - m[5] * m[7]), -(m[1] * m[8] - m[2] * m[7]), (m[1] * m[5] - m[2] * m[4]),
            -(m[3] * m[8] - m[5] * m[6]), (m[0] * m[8] - m[2] * m[6]), -(m[0] * m[5] - m[2] * m[3]),
            (m[3] * m[7] - m[4] * m[6]), -(m[0] * m[7] - m[1] * m[6]), (m[0] * m[4] - m[1] * m[3]),
        ].map { $0 / det }
        return Homography(matrix: inv)
    }

    /// Maps a target point back to the original photo.
    public func project(_ q: TargetPoint) -> ImagePoint? {
        guard let inv = inverse, let p = inv.apply(ImagePoint(x: q.x, y: q.y)) else { return nil }
        return ImagePoint(x: p.x, y: p.y)
    }
}

enum LinearSolver {
    /// Gaussian elimination with partial pivoting. Nil for a singular system.
    static func solve(_ a: [[Double]], _ b: [Double]) -> [Double]? {
        let n = b.count
        var m = a
        var v = b
        for col in 0..<n {
            var pivot = col
            for row in col..<n where abs(m[row][col]) > abs(m[pivot][col]) { pivot = row }
            guard abs(m[pivot][col]) > 1e-10 else { return nil }
            if pivot != col {
                m.swapAt(pivot, col)
                v.swapAt(pivot, col)
            }
            for row in (col + 1)..<n {
                let f = m[row][col] / m[col][col]
                if f == 0 { continue }
                for k in col..<n { m[row][k] -= f * m[col][k] }
                v[row] -= f * v[col]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for row in stride(from: n - 1, through: 0, by: -1) {
            var s = v[row]
            for k in (row + 1)..<n { s -= m[row][k] * x[k] }
            x[row] = s / m[row][row]
        }
        return x.allSatisfy(\.isFinite) ? x : nil
    }
}
