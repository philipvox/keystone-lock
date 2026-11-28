import Foundation

/// A point in a 2D plane. Used for framebuffer pixels, panel coordinates and
/// wall coordinates. Which one is always named at the call site.
public struct Point2: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    public static func + (a: Point2, b: Point2) -> Point2 { Point2(a.x + b.x, a.y + b.y) }
    public static func - (a: Point2, b: Point2) -> Point2 { Point2(a.x - b.x, a.y - b.y) }
    public static func * (a: Point2, s: Double) -> Point2 { Point2(a.x * s, a.y * s) }

    public var length: Double { (x * x + y * y).squareRoot() }
    public func distance(to other: Point2) -> Double { (self - other).length }
}

/// A point or direction in ARKit world space: metres, right-handed, +Y is up.
public struct Vec3: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double

    public init(_ x: Double, _ y: Double, _ z: Double) {
        self.x = x
        self.y = y
        self.z = z
    }

    public static let up = Vec3(0, 1, 0)

    public static func + (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x + b.x, a.y + b.y, a.z + b.z) }
    public static func - (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x - b.x, a.y - b.y, a.z - b.z) }
    public static func * (a: Vec3, s: Double) -> Vec3 { Vec3(a.x * s, a.y * s, a.z * s) }

    public func dot(_ o: Vec3) -> Double { x * o.x + y * o.y + z * o.z }

    public func cross(_ o: Vec3) -> Vec3 {
        Vec3(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x)
    }

    public var length: Double { dot(self).squareRoot() }

    public var normalized: Vec3 {
        let l = length
        return l > 0 ? self * (1 / l) : self
    }
}

/// Four corners of a picture, named as a viewer facing the wall sees them.
public struct Quad: Equatable, Sendable {
    public var topLeft: Point2
    public var topRight: Point2
    public var bottomRight: Point2
    public var bottomLeft: Point2

    public init(topLeft: Point2, topRight: Point2, bottomRight: Point2, bottomLeft: Point2) {
        self.topLeft = topLeft
        self.topRight = topRight
        self.bottomRight = bottomRight
        self.bottomLeft = bottomLeft
    }

    /// An upright rectangle with its top-left at the origin.
    public init(width: Double, height: Double) {
        self.init(topLeft: Point2(0, 0), topRight: Point2(width, 0),
                  bottomRight: Point2(width, height), bottomLeft: Point2(0, height))
    }

    /// Clockwise from top-left, the same order XGIMI's firmware uses.
    public var corners: [Point2] { [topLeft, topRight, bottomRight, bottomLeft] }

    public init(corners c: [Point2]) {
        precondition(c.count == 4)
        self.init(topLeft: c[0], topRight: c[1], bottomRight: c[2], bottomLeft: c[3])
    }

    public func map(_ f: (Point2) -> Point2) -> Quad {
        Quad(corners: corners.map(f))
    }
}

/// A 3x3 projective map between two planes, stored row by row.
public struct Homography: Equatable, Sendable {
    public var m: [Double]

    public init(_ m: [Double]) {
        precondition(m.count == 9)
        self.m = m
    }

    public static let identity = Homography([1, 0, 0, 0, 1, 0, 0, 0, 1])

    public func apply(_ p: Point2) -> Point2 {
        let w = m[6] * p.x + m[7] * p.y + m[8]
        return Point2((m[0] * p.x + m[1] * p.y + m[2]) / w,
                      (m[3] * p.x + m[4] * p.y + m[5]) / w)
    }

    /// `(a * b).apply(p)` is `a.apply(b.apply(p))`.
    public static func * (a: Homography, b: Homography) -> Homography {
        var r = [Double](repeating: 0, count: 9)
        for i in 0..<3 {
            for j in 0..<3 {
                var s = 0.0
                for k in 0..<3 { s += a.m[i * 3 + k] * b.m[k * 3 + j] }
                r[i * 3 + j] = s
            }
        }
        return Homography(r)
    }

    public var determinant: Double {
        m[0] * (m[4] * m[8] - m[5] * m[7])
            - m[1] * (m[3] * m[8] - m[5] * m[6])
            + m[2] * (m[3] * m[7] - m[4] * m[6])
    }

    public func inverse() -> Homography? {
        let d = determinant
        guard abs(d) > 1e-300 else { return nil }
        let a = m
        let adj = [
            a[4] * a[8] - a[5] * a[7], a[2] * a[7] - a[1] * a[8], a[1] * a[5] - a[2] * a[4],
            a[5] * a[6] - a[3] * a[8], a[0] * a[8] - a[2] * a[6], a[2] * a[3] - a[0] * a[5],
            a[3] * a[7] - a[4] * a[6], a[1] * a[6] - a[0] * a[7], a[0] * a[4] - a[1] * a[3],
        ]
        return Homography(adj.map { $0 / d })
    }

    /// Least-squares fit of the map that takes each `from[i]` to `to[i]`.
    /// Needs at least four pairs with no three in a line. Both point sets are
    /// centred and scaled first so pixel-sized and metre-sized numbers mix safely.
    public static func fit(from: [Point2], to: [Point2]) -> Homography? {
        guard from.count == to.count, from.count >= 4 else { return nil }
        let (nf, tf) = normalizing(from)
        let (nt, tt) = normalizing(to)

        // Unknowns h0...h7 with h8 fixed at 1. Two equations per pair, solved
        // through the 8x8 normal equations.
        var ata = [Double](repeating: 0, count: 64)
        var atb = [Double](repeating: 0, count: 8)
        for i in 0..<from.count {
            let p = nf[i]
            let q = nt[i]
            let rows: [([Double], Double)] = [
                ([p.x, p.y, 1, 0, 0, 0, -q.x * p.x, -q.x * p.y], q.x),
                ([0, 0, 0, p.x, p.y, 1, -q.y * p.x, -q.y * p.y], q.y),
            ]
            for (row, rhs) in rows {
                for a in 0..<8 {
                    atb[a] += row[a] * rhs
                    for b in 0..<8 { ata[a * 8 + b] += row[a] * row[b] }
                }
            }
        }
        guard let h = solveLinear(ata, atb, n: 8) else { return nil }
        let normalized = Homography(h + [1])
        guard let ttInv = tt.inverse() else { return nil }
        return ttInv * normalized * tf
    }

    /// The map that takes an upright `width` x `height` rectangle onto `quad`.
    public static func rectToQuad(width: Double, height: Double, quad: Quad) -> Homography? {
        fit(from: Quad(width: width, height: height).corners, to: quad.corners)
    }

    /// Shifts the centroid to the origin and scales the mean distance to sqrt(2).
    private static func normalizing(_ pts: [Point2]) -> ([Point2], Homography) {
        let n = Double(pts.count)
        let cx = pts.reduce(0) { $0 + $1.x } / n
        let cy = pts.reduce(0) { $0 + $1.y } / n
        let mean = pts.reduce(0) { $0 + Point2($1.x - cx, $1.y - cy).length } / n
        let s = mean > 0 ? 2.0.squareRoot() / mean : 1
        let t = Homography([s, 0, -s * cx, 0, s, -s * cy, 0, 0, 1])
        return (pts.map { t.apply($0) }, t)
    }
}

/// Solves `a x = b` for an `n` x `n` system by Gaussian elimination with
/// partial pivoting. Returns nil when the system is singular.
func solveLinear(_ a: [Double], _ b: [Double], n: Int) -> [Double]? {
    var a = a
    var b = b
    for col in 0..<n {
        var pivot = col
        for row in (col + 1)..<n where abs(a[row * n + col]) > abs(a[pivot * n + col]) {
            pivot = row
        }
        guard abs(a[pivot * n + col]) > 1e-12 else { return nil }
        if pivot != col {
            for k in 0..<n { a.swapAt(col * n + k, pivot * n + k) }
            b.swapAt(col, pivot)
        }
        for row in (col + 1)..<n {
            let f = a[row * n + col] / a[col * n + col]
            if f == 0 { continue }
            for k in col..<n { a[row * n + k] -= f * a[col * n + k] }
            b[row] -= f * b[col]
        }
    }
    var x = [Double](repeating: 0, count: n)
    for row in stride(from: n - 1, through: 0, by: -1) {
        var s = b[row]
        for k in (row + 1)..<n { s -= a[row * n + k] * x[k] }
        x[row] = s / a[row * n + row]
    }
    return x
}
