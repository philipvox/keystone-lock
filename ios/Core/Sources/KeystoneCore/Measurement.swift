import Foundation

/// A line of sight from the camera through one pixel, in world space.
public struct Ray: Equatable, Sendable {
    public var origin: Vec3
    public var direction: Vec3

    public init(origin: Vec3, direction: Vec3) {
        self.origin = origin
        self.direction = direction
    }
}

public enum MeasureError: Error, Equatable {
    /// Too few depth points to find the wall.
    case noWall
    /// The surface found is closer to a floor or ceiling than a wall.
    case notAWall
    /// Fewer than four pattern corners were seen often enough.
    case tooFewCorners
}

/// Collects what the camera saw over many frames and turns it into pattern
/// positions on the wall.
///
/// Two things come in per frame. Depth points say where the wall is. Rays say
/// in which direction each pattern corner was seen. The wall is fitted once
/// from all the depth points, and each corner is placed where its rays meet
/// that wall. The depth map is coarse (256 x 192) but there are thousands of
/// points, so the wall comes out well. The rays come from the full-resolution
/// camera image, so the corners do too. Neither would be good enough alone.
public struct Measurement: Sendable {
    public struct Result: Equatable, Sendable {
        public var observations: [Observation]
        public var wall: WallFrame
        /// Typical distance of the depth points from the fitted wall, in metres.
        public var wallRoughness: Double
        /// From the phone to the wall, in metres.
        public var distance: Double
    }

    public private(set) var frames = 0
    public private(set) var depthPoints: [Vec3] = []
    private var rays: [Int: [Ray]] = [:]
    private var drawn: [Int: Point2] = [:]
    private var viewer = Vec3(0, 0, 0)
    private var fallbackPlane: Plane?

    /// Most depth points kept. More adds time without adding accuracy.
    public static let depthLimit = 12_000
    /// A corner must be seen in at least this many frames to count.
    public static let minimumSightings = 3

    public init() {}

    /// Adds one camera frame.
    /// - Parameters:
    ///   - matches: pattern corners found in the image, each with its ray.
    ///   - depth: world positions of depth samples on and around the pattern.
    ///   - camera: where the phone was.
    ///   - detectedPlane: a wall ARKit found by itself, used only when depth is too sparse.
    public mutating func add(matches: [(match: ImageMatch, ray: Ray)], depth: [Vec3],
                             camera: Vec3, detectedPlane: Plane? = nil) {
        frames += 1
        viewer = camera
        if let detectedPlane { fallbackPlane = detectedPlane }
        for (match, ray) in matches {
            let key = match.markerID * 4 + match.cornerIndex
            rays[key, default: []].append(ray)
            drawn[key] = match.framebuffer
        }
        depthPoints.append(contentsOf: depth)
        if depthPoints.count > Self.depthLimit {
            // Keep every other point, spread across all frames so far.
            depthPoints = depthPoints.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
        }
    }

    public func result() throws -> Result {
        let plane: Plane
        if depthPoints.count >= 200, let fitted = Plane.fitRobust(depthPoints) {
            plane = fitted
        } else if let fallbackPlane {
            plane = fallbackPlane
        } else {
            throw MeasureError.noWall
        }
        guard let wall = WallFrame(plane: plane, viewer: viewer), wall.leanDegrees < 20 else {
            throw MeasureError.notAWall
        }

        var observations: [Observation] = []
        for (key, sightings) in rays.sorted(by: { $0.key < $1.key }) {
            let hits = sightings.compactMap { plane.intersect(origin: $0.origin, direction: $0.direction) }
            guard hits.count >= Self.minimumSightings, let place = median(hits), let point = drawn[key] else { continue }
            observations.append(Observation(framebuffer: point, wall: wall.project(place)))
        }
        guard observations.count >= 4 else { throw MeasureError.tooFewCorners }

        let distances = depthPoints.map { abs(plane.distance(to: $0)) }.sorted()
        let roughness = distances.isEmpty ? 0 : distances[distances.count / 2]
        return Result(observations: observations, wall: wall, wallRoughness: roughness,
                      distance: abs(plane.distance(to: viewer)))
    }
}
