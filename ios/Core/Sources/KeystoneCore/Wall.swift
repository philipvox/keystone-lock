import Foundation

/// A flat surface in world space.
public struct Plane: Equatable, Sendable {
    public var point: Vec3
    /// Unit length.
    public var normal: Vec3

    public init(point: Vec3, normal: Vec3) {
        self.point = point
        self.normal = normal.normalized
    }

    /// Signed distance from the plane, positive on the side the normal points to.
    public func distance(to p: Vec3) -> Double {
        (p - point).dot(normal)
    }

    /// Where a ray meets the plane, or nil when it runs parallel or points away.
    public func intersect(origin: Vec3, direction: Vec3) -> Vec3? {
        let denom = direction.dot(normal)
        guard abs(denom) > 1e-9 else { return nil }
        let t = (point - origin).dot(normal) / denom
        guard t > 0 else { return nil }
        return origin + direction * t
    }

    /// Least-squares plane through the points: the centroid, with the normal
    /// along the direction the points spread least.
    public static func fit(_ points: [Vec3]) -> Plane? {
        guard points.count >= 3 else { return nil }
        let n = Double(points.count)
        let c = points.reduce(Vec3(0, 0, 0), +) * (1 / n)
        var xx = 0.0, xy = 0.0, xz = 0.0, yy = 0.0, yz = 0.0, zz = 0.0
        for p in points {
            let d = p - c
            xx += d.x * d.x
            xy += d.x * d.y
            xz += d.x * d.z
            yy += d.y * d.y
            yz += d.y * d.z
            zz += d.z * d.z
        }
        let (values, vectors) = symmetricEigen3([xx, xy, xz, xy, yy, yz, xz, yz, zz])
        guard let smallest = values.indices.min(by: { values[$0] < values[$1] }) else { return nil }
        let normal = vectors[smallest]
        guard normal.length > 0.5 else { return nil }
        // Three points in a line, or all points the same, do not define a plane.
        let sorted = values.sorted()
        guard sorted[1] > 1e-12 else { return nil }
        return Plane(point: c, normal: normal)
    }

    /// Fits, drops points further than `tolerance` metres from the result, and
    /// fits again. LiDAR depth has stray samples at edges and on shiny or very
    /// dark patches, and a plain least-squares fit would be pulled by them.
    public static func fitRobust(_ points: [Vec3], tolerance: Double = 0.02, passes: Int = 3) -> Plane? {
        guard var plane = fit(points) else { return nil }
        var kept = points
        for _ in 0..<passes {
            let next = points.filter { abs(plane.distance(to: $0)) <= tolerance }
            guard next.count >= 3, next.count != kept.count, let refit = fit(next) else { break }
            kept = next
            plane = refit
        }
        return plane
    }
}

/// A 2D coordinate system painted on the wall: x runs right and y runs down,
/// as a viewer standing in the room sees it. "Right" and "down" come from
/// gravity, which is what makes the final picture level.
public struct WallFrame: Equatable, Sendable {
    public var origin: Vec3
    public var right: Vec3
    public var down: Vec3
    /// Points from the wall toward the viewer.
    public var normal: Vec3

    /// - Parameters:
    ///   - plane: the wall.
    ///   - viewer: any point on the room side of the wall, such as the phone.
    ///   - up: the world's up direction. ARKit's gravity alignment makes this +Y.
    /// Returns nil for a floor or ceiling, where "level" has no meaning.
    public init?(plane: Plane, viewer: Vec3, up: Vec3 = .up) {
        var n = plane.normal
        if plane.distance(to: viewer) < 0 { n = n * -1 }
        let upInPlane = up - n * up.dot(n)
        guard upInPlane.length > 0.2 else { return nil }
        let u = upInPlane.normalized
        let forward = n * -1
        self.origin = plane.point
        self.normal = n
        self.right = forward.cross(u).normalized
        self.down = u * -1
    }

    public func project(_ p: Vec3) -> Point2 {
        let d = p - origin
        return Point2(d.dot(right), d.dot(down))
    }

    public func unproject(_ p: Point2) -> Vec3 {
        origin + right * p.x + down * p.y
    }

    /// How far the wall leans from vertical, in degrees. Near zero for a real wall.
    public var leanDegrees: Double {
        let s = max(-1, min(1, normal.dot(.up)))
        return abs(asin(s)) * 180 / .pi
    }
}

/// Component-wise median. Used to merge the same marker corner seen in many frames.
public func median(_ points: [Vec3]) -> Vec3? {
    guard !points.isEmpty else { return nil }
    func mid(_ values: [Double]) -> Double {
        let s = values.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
    return Vec3(mid(points.map(\.x)), mid(points.map(\.y)), mid(points.map(\.z)))
}

/// Eigenvalues and unit eigenvectors of a symmetric 3x3 matrix (row-major),
/// by Jacobi rotations. Small, dependable, and needs no linear algebra library.
func symmetricEigen3(_ input: [Double]) -> ([Double], [Vec3]) {
    var a = input
    var v: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
    for _ in 0..<60 {
        var p = 0, q = 1
        var largest = abs(a[1])
        if abs(a[2]) > largest { largest = abs(a[2]); p = 0; q = 2 }
        if abs(a[5]) > largest { largest = abs(a[5]); p = 1; q = 2 }
        if largest < 1e-15 { break }

        let app = a[p * 3 + p], aqq = a[q * 3 + q], apq = a[p * 3 + q]
        let theta = (aqq - app) / (2 * apq)
        let t = (theta >= 0 ? 1.0 : -1.0) / (abs(theta) + (theta * theta + 1).squareRoot())
        let c = 1 / (t * t + 1).squareRoot()
        let s = t * c

        for k in 0..<3 {
            let akp = a[k * 3 + p], akq = a[k * 3 + q]
            a[k * 3 + p] = c * akp - s * akq
            a[k * 3 + q] = s * akp + c * akq
        }
        for k in 0..<3 {
            let apk = a[p * 3 + k], aqk = a[q * 3 + k]
            a[p * 3 + k] = c * apk - s * aqk
            a[q * 3 + k] = s * apk + c * aqk
        }
        for k in 0..<3 {
            let vkp = v[k * 3 + p], vkq = v[k * 3 + q]
            v[k * 3 + p] = c * vkp - s * vkq
            v[k * 3 + q] = s * vkp + c * vkq
        }
    }
    let values = [a[0], a[4], a[8]]
    let vectors = (0..<3).map { Vec3(v[$0], v[3 + $0], v[6 + $0]).normalized }
    return (values, vectors)
}
