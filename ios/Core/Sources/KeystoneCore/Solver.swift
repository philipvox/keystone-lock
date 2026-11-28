import Foundation

/// The numbers that describe one projector's keystone system.
public struct PanelSpec: Equatable, Sendable {
    /// Size of the Android screen the pattern is drawn on.
    public var framebufferWidth: Double
    public var framebufferHeight: Double
    /// Size of the coordinate space the firmware's keystone corners live in.
    public var panelWidth: Double
    public var panelHeight: Double
    /// How far one arrow press moves a corner.
    public var stepX: Double
    public var stepY: Double

    public init(framebufferWidth: Double, framebufferHeight: Double,
                panelWidth: Double, panelHeight: Double, stepX: Double, stepY: Double) {
        self.framebufferWidth = framebufferWidth
        self.framebufferHeight = framebufferHeight
        self.panelWidth = panelWidth
        self.panelHeight = panelHeight
        self.stepX = stepX
        self.stepY = stepY
    }

    /// Measured on a Horizon Pro (XK03H), firmware RT.3.22.314.
    public static let xgimiHorizonPro = PanelSpec(
        framebufferWidth: 1920, framebufferHeight: 1080,
        panelWidth: 3840, panelHeight: 2160, stepX: 6, stepY: 3)

    public var fullPanel: Quad { Quad(width: panelWidth, height: panelHeight) }
    public var framebuffer: Quad { Quad(width: framebufferWidth, height: framebufferHeight) }
}

/// One point of the pattern: where the projector drew it, and where it landed.
public struct Observation: Equatable, Sendable {
    public var framebuffer: Point2
    public var wall: Point2

    public init(framebuffer: Point2, wall: Point2) {
        self.framebuffer = framebuffer
        self.wall = wall
    }
}

public enum SolveError: Error, Equatable {
    /// Fewer than four pattern points were measured.
    case tooFewPoints
    /// The points do not pin down a projection (all in a line, or badly noisy).
    case degenerate
    /// The picture appears flipped. Check the projector's placement setting.
    case mirrored
    /// No 16:9 rectangle fits inside the lit area.
    case noRectangle
    /// The requested picture reaches past what the projector can light.
    case outOfReach
}

/// How close a picture on the wall is to a level rectangle of the wanted shape.
public struct Quality: Equatable, Sendable {
    /// How far the top and bottom edges are from the wanted tilt. The worse of the two.
    public var levelDegrees: Double
    /// The picture's own tilt against true horizontal. Positive is clockwise
    /// as you face the wall (right side lower).
    public var tiltDegrees: Double
    /// Worst corner angle's distance from 90 degrees.
    public var squarenessDegrees: Double
    /// Width over height, as a percentage off the wanted ratio.
    public var aspectErrorPercent: Double

    public init(levelDegrees: Double, tiltDegrees: Double = 0, squarenessDegrees: Double, aspectErrorPercent: Double) {
        self.levelDegrees = levelDegrees
        self.tiltDegrees = tiltDegrees
        self.squarenessDegrees = squarenessDegrees
        self.aspectErrorPercent = aspectErrorPercent
    }

    /// - Parameters:
    ///   - quad: the picture in wall coordinates (x right, y down).
    ///   - wantedTilt: the tilt the picture is meant to have. Zero is level to
    ///     gravity. A screen that hangs a little crooked needs something else.
    public init(of quad: Quad, aspect: Double, wantedTilt: Double = 0) {
        func slope(_ a: Point2, _ b: Point2) -> Double {
            atan2(b.y - a.y, b.x - a.x) * 180 / .pi
        }
        let c = quad.corners
        var worstCorner = 0.0
        for i in 0..<4 {
            let prev = c[(i + 3) % 4] - c[i]
            let next = c[(i + 1) % 4] - c[i]
            let cosine = (prev.x * next.x + prev.y * next.y) / (prev.length * next.length)
            let angle = acos(max(-1, min(1, cosine))) * 180 / .pi
            worstCorner = max(worstCorner, abs(angle - 90))
        }
        let width = (quad.topLeft.distance(to: quad.topRight)
            + quad.bottomLeft.distance(to: quad.bottomRight)) / 2
        let height = (quad.topLeft.distance(to: quad.bottomLeft)
            + quad.topRight.distance(to: quad.bottomRight)) / 2
        let top = slope(quad.topLeft, quad.topRight)
        let bottom = slope(quad.bottomLeft, quad.bottomRight)
        self.levelDegrees = max(abs(top - wantedTilt), abs(bottom - wantedTilt))
        self.tiltDegrees = (top + bottom) / 2
        self.squarenessDegrees = worstCorner
        self.aspectErrorPercent = (width / height / aspect - 1) * 100
    }
}

public struct Solution: Equatable, Sendable {
    /// Framebuffer pixels to wall coordinates, as measured (current correction included).
    public var framebufferToWall: Homography
    /// Panel coordinates to wall coordinates: the projector's raw throw.
    public var panelToWall: Homography
    /// The picture as it sits on the wall now.
    public var currentOnWall: Quad
    /// Everything the projector can light, on the wall.
    public var litArea: Quad
    /// The rectangle the picture will be moved to, on the wall.
    public var target: Quad
    /// The same rectangle as a centre, a width and a tilt, ready to be nudged.
    public var placement: Placement
    /// Keystone corners to set, in panel coordinates, on the firmware's step grid.
    public var corners: Quad
    /// The same corners before rounding to the step grid.
    public var exactCorners: Quad
    /// What the picture will be once `corners` are applied, rounding included.
    public var predicted: Quality
}

/// Which rectangle to aim for.
public enum Fit: Equatable, Sendable {
    /// Keep the picture where it is and about the size it is. Only its shape
    /// and tilt change. This is the default: people have usually already put
    /// the picture where they want it.
    case keepCurrent
    /// The biggest rectangle the projector can light, wherever that falls.
    case largest
}

/// A 16:9 picture on the wall, described the way a person would adjust it.
public struct Placement: Equatable, Sendable {
    /// In wall coordinates (metres, x right, y down).
    public var centre: Point2
    public var width: Double
    /// Against true horizontal. Positive is clockwise as you face the wall.
    public var tiltDegrees: Double

    public init(centre: Point2, width: Double, tiltDegrees: Double) {
        self.centre = centre
        self.width = width
        self.tiltDegrees = tiltDegrees
    }

    public func quad(aspect: Double) -> Quad {
        let halfW = width / 2, halfH = width / aspect / 2
        let angle = tiltDegrees * .pi / 180
        let c = cos(angle), s = sin(angle)
        // With y running down, this turns the picture clockwise for a positive angle.
        func corner(_ x: Double, _ y: Double) -> Point2 {
            Point2(centre.x + x * c - y * s, centre.y + x * s + y * c)
        }
        return Quad(topLeft: corner(-halfW, -halfH), topRight: corner(halfW, -halfH),
                    bottomRight: corner(halfW, halfH), bottomLeft: corner(-halfW, halfH))
    }
}

/// What the projector does to the picture before any correction.
public struct ThrowReport: Equatable, Sendable {
    /// Positive when the uncorrected picture's right edge is taller than its left.
    public var rightVersusLeftPercent: Double
    /// Positive when the uncorrected picture's top edge is wider than its bottom.
    public var topVersusBottomPercent: Double
    /// Tilt of the uncorrected picture. Positive is clockwise as you face the wall.
    public var tiltDegrees: Double

    public init(litArea q: Quad) {
        let left = q.topLeft.distance(to: q.bottomLeft)
        let right = q.topRight.distance(to: q.bottomRight)
        let top = q.topLeft.distance(to: q.topRight)
        let bottom = q.bottomLeft.distance(to: q.bottomRight)
        rightVersusLeftPercent = (right / left - 1) * 100
        topVersusBottomPercent = (top / bottom - 1) * 100
        tiltDegrees = Quality(of: q, aspect: 16.0 / 9.0).tiltDegrees
    }
}

public enum Solver {
    /// Works out the keystone corners that put a level rectangle on the wall.
    ///
    /// - Parameters:
    ///   - observations: pattern points, drawn position and measured wall position.
    ///   - currentCorners: the keystone corners in effect while the pattern was measured.
    ///   - aspect: width over height of the wanted picture.
    ///   - fit: whether to stay where the picture is or fill the lit area.
    ///   - tiltDegrees: tilt to give the picture. Zero is level to gravity.
    ///   - inset: fraction to shrink the result by, to keep clear of the lit area's edge.
    public static func solve(observations: [Observation], currentCorners: Quad,
                             spec: PanelSpec = .xgimiHorizonPro,
                             aspect: Double = 16.0 / 9.0, fit: Fit = .keepCurrent,
                             tiltDegrees: Double = 0, inset: Double = 0) throws -> Solution {
        guard observations.count >= 4 else { throw SolveError.tooFewPoints }
        guard let fbToWall = Homography.fit(from: observations.map(\.framebuffer),
                                            to: observations.map(\.wall)),
              let keystone = Homography.rectToQuad(width: spec.framebufferWidth,
                                                   height: spec.framebufferHeight,
                                                   quad: currentCorners),
              let keystoneInverse = keystone.inverse()
        else { throw SolveError.degenerate }

        // The pattern went framebuffer -> (keystone) -> panel -> (lens) -> wall.
        // Undoing the known keystone step leaves the lens's own mapping.
        let panelToWall = fbToWall * keystoneInverse
        guard let wallToPanel = panelToWall.inverse() else { throw SolveError.degenerate }

        let lit = spec.fullPanel.map(panelToWall.apply)
        guard lit.topLeft.x < lit.topRight.x, lit.bottomLeft.x < lit.bottomRight.x,
              lit.topLeft.y < lit.bottomLeft.y, lit.topRight.y < lit.bottomRight.y
        else { throw SolveError.mirrored }

        var target: Quad
        switch fit {
        case .keepCurrent:
            guard let kept = rectangle(matching: currentCorners.map(panelToWall.apply),
                                       aspect: aspect, inside: lit)
            else { throw SolveError.noRectangle }
            target = kept
        case .largest:
            guard let biggest = largestRectangle(in: lit, aspect: aspect) else { throw SolveError.noRectangle }
            target = biggest
        }
        if inset > 0 { target = shrink(target, by: inset) }

        // Turn the level rectangle to the wanted tilt about its centre, and
        // shrink it if a turned corner now pokes out of the lit area.
        var placement = Placement(
            centre: Point2((target.topLeft.x + target.bottomRight.x) / 2, (target.topLeft.y + target.bottomRight.y) / 2),
            width: target.topRight.x - target.topLeft.x, tiltDegrees: tiltDegrees)
        if tiltDegrees != 0 {
            if !placement.quad(aspect: aspect).corners.allSatisfy({ contains(lit, $0) }) {
                var low = 0.0, high = placement.width
                for _ in 0..<50 {
                    placement.width = (low + high) / 2
                    if placement.quad(aspect: aspect).corners.allSatisfy({ contains(lit, $0) }) {
                        low = placement.width
                    } else {
                        high = placement.width
                    }
                }
                guard low > 0 else { throw SolveError.noRectangle }
                placement.width = low
            }
            target = placement.quad(aspect: aspect)
        }

        let exact = target.map(wallToPanel.apply)
        let snapped = Quad(corners: zip(exact.corners, currentCorners.corners).map { want, have in
            Point2(snap(want.x, from: have.x, step: spec.stepX, limit: spec.panelWidth),
                   snap(want.y, from: have.y, step: spec.stepY, limit: spec.panelHeight))
        })

        return Solution(
            framebufferToWall: fbToWall,
            panelToWall: panelToWall,
            currentOnWall: currentCorners.map(panelToWall.apply),
            litArea: lit,
            target: target,
            placement: placement,
            corners: snapped,
            exactCorners: exact,
            predicted: Quality(of: snapped.map(panelToWall.apply), aspect: aspect, wantedTilt: tiltDegrees))
    }

    /// Keystone corners for a picture placed by hand. Uses the projector's
    /// raw throw from an earlier measurement, so nothing is measured again.
    /// Throws `outOfReach` when the picture would leave the lit area.
    public static func place(_ placement: Placement, panelToWall: Homography, currentCorners: Quad,
                             spec: PanelSpec = .xgimiHorizonPro,
                             aspect: Double = 16.0 / 9.0) throws -> Quad {
        guard placement.width > 0, let wallToPanel = panelToWall.inverse() else { throw SolveError.degenerate }
        let lit = spec.fullPanel.map(panelToWall.apply)
        let target = placement.quad(aspect: aspect)
        guard target.corners.allSatisfy({ contains(lit, $0) }) else { throw SolveError.outOfReach }
        let exact = target.map(wallToPanel.apply)
        return Quad(corners: zip(exact.corners, currentCorners.corners).map { want, have in
            Point2(snap(want.x, from: have.x, step: spec.stepX, limit: spec.panelWidth),
                   snap(want.y, from: have.y, step: spec.stepY, limit: spec.panelHeight))
        })
    }

    /// Judges a finished correction from a fresh measurement of the pattern.
    public static func assess(observations: [Observation], spec: PanelSpec = .xgimiHorizonPro,
                              aspect: Double = 16.0 / 9.0, wantedTilt: Double = 0) throws -> Quality {
        guard observations.count >= 4 else { throw SolveError.tooFewPoints }
        guard let fbToWall = Homography.fit(from: observations.map(\.framebuffer),
                                            to: observations.map(\.wall))
        else { throw SolveError.degenerate }
        return Quality(of: spec.framebuffer.map(fbToWall.apply), aspect: aspect, wantedTilt: wantedTilt)
    }

    /// How far, on average, the measured points sit from where a single flat
    /// projection would put them. In wall units (metres). A small number means
    /// the points agree with each other. A large one means noisy measurement,
    /// a wall that is not flat, or a projector whose correction is not a plain
    /// four-corner warp.
    public static func spread(of observations: [Observation]) -> Double? {
        guard observations.count >= 5,
              let fit = Homography.fit(from: observations.map(\.framebuffer), to: observations.map(\.wall))
        else { return nil }
        let squared = observations.reduce(0.0) { sum, o in
            let d = fit.apply(o.framebuffer).distance(to: o.wall)
            return sum + d * d
        }
        return (squared / Double(observations.count)).squareRoot()
    }

    /// The firmware can only reach `from` plus a whole number of steps.
    static func snap(_ value: Double, from: Double, step: Double, limit: Double) -> Double {
        var steps = ((value - from) / step).rounded()
        while from + steps * step > limit { steps -= 1 }
        while from + steps * step < 0 { steps += 1 }
        return from + steps * step
    }

    static func shrink(_ quad: Quad, by fraction: Double) -> Quad {
        let c = quad.corners
        let centre = Point2(c.reduce(0) { $0 + $1.x } / 4, c.reduce(0) { $0 + $1.y } / 4)
        return quad.map { centre + ($0 - centre) * (1 - fraction) }
    }

    /// The upright rectangle of the given shape that sits where `picture` sits
    /// and is about its size.
    ///
    /// The centre is the picture's centre. The width splits the difference
    /// between what the picture's width asks for and what its height asks for,
    /// so a picture that is too wide and one that is too tall both end up
    /// about the size they started. If that reaches past what the projector
    /// can light, it is shrunk about its centre until it fits.
    public static func rectangle(matching picture: Quad, aspect: Double, inside lit: Quad) -> Quad? {
        let c = picture.corners
        let centre = Point2(c.reduce(0) { $0 + $1.x } / 4, c.reduce(0) { $0 + $1.y } / 4)
        let width = (picture.topLeft.distance(to: picture.topRight)
            + picture.bottomLeft.distance(to: picture.bottomRight)) / 2
        let height = (picture.topLeft.distance(to: picture.bottomLeft)
            + picture.topRight.distance(to: picture.bottomRight)) / 2
        guard width > 0, height > 0, contains(lit, centre) else { return nil }

        func rectangle(_ w: Double) -> Quad {
            let halfW = w / 2, halfH = w / aspect / 2
            return Quad(topLeft: Point2(centre.x - halfW, centre.y - halfH),
                        topRight: Point2(centre.x + halfW, centre.y - halfH),
                        bottomRight: Point2(centre.x + halfW, centre.y + halfH),
                        bottomLeft: Point2(centre.x - halfW, centre.y + halfH))
        }

        let wanted = (width + height * aspect) / 2
        if rectangle(wanted).corners.allSatisfy({ contains(lit, $0) }) { return rectangle(wanted) }
        var low = 0.0, high = wanted
        for _ in 0..<50 {
            let mid = (low + high) / 2
            if rectangle(mid).corners.allSatisfy({ contains(lit, $0) }) { low = mid } else { high = mid }
        }
        return low > 0 ? rectangle(low) : nil
    }

    /// Whether a point is inside a convex quad, edges included.
    static func contains(_ quad: Quad, _ p: Point2) -> Bool {
        let c = quad.corners
        var sign = 0.0
        for i in 0..<4 {
            let a = c[i], b = c[(i + 1) % 4]
            let cross = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
            if abs(cross) < 1e-12 { continue }
            if sign == 0 { sign = cross > 0 ? 1 : -1 } else if (cross > 0 ? 1.0 : -1.0) != sign { return false }
        }
        return true
    }

    /// The largest upright rectangle of the given shape inside a convex quad.
    ///
    /// The rectangle is described by its centre (cx, cy) and width w. Each of
    /// its corners must be on the inner side of each of the quad's edges, which
    /// is 16 inequalities that are linear in (cx, cy, w). The best w is at a
    /// point where three of them hold with equality, so every triple is tried.
    public static func largestRectangle(in quad: Quad, aspect: Double) -> Quad? {
        let c = quad.corners
        let centroid = Point2(c.reduce(0) { $0 + $1.x } / 4, c.reduce(0) { $0 + $1.y } / 4)

        // Each row is (a, b, w coefficient, d) meaning a*cx + b*cy + k*w >= d.
        var rows: [[Double]] = []
        for i in 0..<4 {
            let p = c[i]
            let q = c[(i + 1) % 4]
            var nx = -(q.y - p.y)
            var ny = q.x - p.x
            if nx * (centroid.x - p.x) + ny * (centroid.y - p.y) < 0 {
                nx = -nx
                ny = -ny
            }
            let length = (nx * nx + ny * ny).squareRoot()
            guard length > 0 else { return nil }
            nx /= length
            ny /= length
            let d = nx * p.x + ny * p.y
            for sx in [-0.5, 0.5] {
                for sy in [-0.5, 0.5] {
                    rows.append([nx, ny, sx * nx + sy * ny / aspect, d])
                }
            }
        }

        let scale = max(c.map { $0.distance(to: centroid) }.max() ?? 1, 1e-9)
        let tolerance = 1e-9 * scale
        var best: (cx: Double, cy: Double, w: Double)?
        for i in 0..<rows.count {
            for j in (i + 1)..<rows.count {
                for k in (j + 1)..<rows.count {
                    let a = Array(rows[i][0..<3]) + Array(rows[j][0..<3]) + Array(rows[k][0..<3])
                    let b = [rows[i][3], rows[j][3], rows[k][3]]
                    guard let s = solveLinear(a, b, n: 3), s[2] > 0 else { continue }
                    if let current = best, s[2] <= current.w { continue }
                    let feasible = rows.allSatisfy { r in
                        r[0] * s[0] + r[1] * s[1] + r[2] * s[2] >= r[3] - tolerance
                    }
                    if feasible { best = (s[0], s[1], s[2]) }
                }
            }
        }
        guard let r = best else { return nil }
        let halfW = r.w / 2
        let halfH = r.w / aspect / 2
        return Quad(topLeft: Point2(r.cx - halfW, r.cy - halfH),
                    topRight: Point2(r.cx + halfW, r.cy - halfH),
                    bottomRight: Point2(r.cx + halfW, r.cy + halfH),
                    bottomLeft: Point2(r.cx - halfW, r.cy + halfH))
    }
}
