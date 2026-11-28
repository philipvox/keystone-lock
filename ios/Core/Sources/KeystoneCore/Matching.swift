import Foundation

/// One QR code of the pattern as the projector drew it.
public struct Marker: Equatable, Sendable {
    public var id: Int
    /// Clockwise from top-left, in framebuffer pixels.
    public var corners: [Point2]

    public init(id: Int, corners: [Point2]) {
        self.id = id
        self.corners = corners
    }

    public var centre: Point2 {
        Point2(corners.reduce(0) { $0 + $1.x } / Double(corners.count),
               corners.reduce(0) { $0 + $1.y } / Double(corners.count))
    }
}

/// One QR code as the camera saw it: which one, and its four corners in the
/// image, in whatever order the detector reported them.
public struct Detection: Equatable, Sendable {
    public var id: Int
    public var corners: [Point2]

    public init(id: Int, corners: [Point2]) {
        self.id = id
        self.corners = corners
    }
}

/// A framebuffer point paired with where the camera saw it.
public struct ImageMatch: Equatable, Sendable {
    public var markerID: Int
    /// 0...3, clockwise from the marker's top-left.
    public var cornerIndex: Int
    public var framebuffer: Point2
    public var image: Point2

    public init(markerID: Int, cornerIndex: Int, framebuffer: Point2, image: Point2) {
        self.markerID = markerID
        self.cornerIndex = cornerIndex
        self.framebuffer = framebuffer
        self.image = image
    }
}

public enum Matching {
    /// Pairs each detected corner with the pattern corner it belongs to.
    ///
    /// A QR detector names a code's corners by the code's own orientation,
    /// which is not something to lean on when the phone can be held any way up.
    /// So the code centres are used first to get a rough map from the pattern
    /// to the image, and each detected corner is then given to the pattern
    /// corner that map puts closest to it.
    ///
    /// Needs at least four different codes in view. Returns an empty list otherwise.
    public static func match(markers: [Marker], detections: [Detection]) -> [ImageMatch] {
        let byID = Dictionary(markers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<Int>()
        let usable = detections.filter { d in
            d.corners.count == 4 && byID[d.id] != nil && seen.insert(d.id).inserted
        }
        guard usable.count >= 4 else { return [] }

        let centresDrawn = usable.map { byID[$0.id]!.centre }
        let centresSeen = usable.map { d in
            Point2(d.corners.reduce(0) { $0 + $1.x } / 4, d.corners.reduce(0) { $0 + $1.y } / 4)
        }
        guard let rough = Homography.fit(from: centresDrawn, to: centresSeen) else { return [] }

        var result: [ImageMatch] = []
        for detection in usable {
            let marker = byID[detection.id]!
            let expected = marker.corners.map(rough.apply)
            var taken = Set<Int>()
            var pairs: [ImageMatch] = []
            for (index, target) in expected.enumerated() {
                let candidates = detection.corners.indices.filter { !taken.contains($0) }
                guard let nearest = candidates.min(by: {
                    detection.corners[$0].distance(to: target) < detection.corners[$1].distance(to: target)
                }) else { break }
                taken.insert(nearest)
                pairs.append(ImageMatch(markerID: marker.id, cornerIndex: index,
                                        framebuffer: marker.corners[index], image: detection.corners[nearest]))
            }
            if pairs.count == 4 { result.append(contentsOf: pairs) }
        }
        return result
    }
}
