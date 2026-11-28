import ARKit
import KeystoneCore
import Vision

/// What one camera frame contributed.
struct FrameSample {
    /// Numbers of the pattern's QR codes seen in this frame.
    var markerIDs: Set<Int> = []
    /// The middle code's text, which carries the projector's address and token.
    var connectionPayload: String?
    var matches: [(match: ImageMatch, ray: Ray)] = []
    /// Pattern dots located in this frame.
    var dotsFound = 0
    var depth: [Vec3] = []
    var camera = Vec3(0, 0, 0)
    var detectedWall: Plane?
}

/// Turns an ARKit frame into QR detections, rays and wall depth points.
/// Everything here runs off the main thread.
enum FrameProcessor {
    static func process(frame: ARFrame, markers: [Marker], dots: [Point2], dotRadius: Double,
                        wantGeometry: Bool) -> FrameSample {
        var sample = FrameSample()
        let image = frame.capturedImage
        let width = Double(CVPixelBufferGetWidth(image))
        let height = Double(CVPixelBufferGetHeight(image))

        // 1. Read the QR codes. The buffer is in the sensor's own orientation,
        //    which is also the orientation ARKit's intrinsics describe.
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try? VNImageRequestHandler(cvPixelBuffer: image, orientation: .up, options: [:]).perform([request])

        var detections: [Detection] = []
        for observation in request.results ?? [] {
            guard let text = observation.payloadStringValue, text.hasPrefix("KL"),
                  let id = Int(text.dropFirst(2).prefix { $0.isNumber }) else { continue }
            sample.markerIDs.insert(id)
            if text.contains("|") { sample.connectionPayload = text }
            // Vision's coordinates run 0...1 with the origin at the bottom-left.
            let corners = [observation.topLeft, observation.topRight, observation.bottomRight, observation.bottomLeft]
                .map { Point2(Double($0.x) * width, (1 - Double($0.y)) * height) }
            detections.append(Detection(id: id, corners: corners))
        }
        guard wantGeometry, !markers.isEmpty else { return sample }

        // 2. A ray through each matched corner.
        let k = frame.camera.intrinsics
        let fx = Double(k[0][0]), fy = Double(k[1][1]), cx = Double(k[2][0]), cy = Double(k[2][1])
        let pose = frame.camera.transform
        let origin = Vec3(Double(pose.columns.3.x), Double(pose.columns.3.y), Double(pose.columns.3.z))
        sample.camera = origin

        /// Camera space has +x right, +y up and looks down -z. Image y runs down.
        func toWorld(_ x: Double, _ y: Double, _ z: Double, asPoint: Bool) -> Vec3 {
            let v = pose * simd_float4(Float(x), Float(y), Float(z), asPoint ? 1 : 0)
            return Vec3(Double(v.x), Double(v.y), Double(v.z))
        }

        // The QR codes say roughly where everything is. The dots are what gets
        // measured, because a dot's centre can be found far more exactly than a
        // code's corner. Fall back to the code corners only if too few dots show.
        var matches = Matching.match(markers: markers, detections: detections)
        let dotMatches = findDots(in: image, codes: matches, dots: dots, dotRadius: dotRadius)
        sample.dotsFound = dotMatches.count
        if dotMatches.count >= 12 { matches = dotMatches }
        sample.matches = matches.map { match in
            let direction = toWorld((match.image.x - cx) / fx, -(match.image.y - cy) / fy, -1, asPoint: false)
            return (match, Ray(origin: origin, direction: direction.normalized))
        }
        guard !matches.isEmpty else { return sample }

        // 3. Depth points across the pattern, from the LiDAR depth map.
        let xs = matches.map(\.image.x), ys = matches.map(\.image.y)
        let box = (minX: xs.min()!, maxX: xs.max()!, minY: ys.min()!, maxY: ys.max()!)
        if let depthData = frame.sceneDepth {
            sample.depth = depthPoints(depthData, box: box, imageWidth: width, imageHeight: height) { u, v, d in
                toWorld((u - cx) / fx * d, -(v - cy) / fy * d, -d, asPoint: true)
            }
        }

        // 4. A wall ARKit found by itself, in case depth is sparse on a dark wall.
        let centreRay = Ray(origin: origin,
                            direction: toWorld(((box.minX + box.maxX) / 2 - cx) / fx,
                                               -((box.minY + box.maxY) / 2 - cy) / fy, -1, asPoint: false))
        var nearest = Double.infinity
        for case let anchor as ARPlaneAnchor in frame.anchors where anchor.alignment == .vertical {
            let t = anchor.transform
            // A plane anchor's own +Y axis is the plane's normal.
            let plane = Plane(point: Vec3(Double(t.columns.3.x), Double(t.columns.3.y), Double(t.columns.3.z)),
                              normal: Vec3(Double(t.columns.1.x), Double(t.columns.1.y), Double(t.columns.1.z)))
            if let hit = plane.intersect(origin: centreRay.origin, direction: centreRay.direction) {
                let distance = (hit - origin).length
                if distance < nearest {
                    nearest = distance
                    sample.detectedWall = plane
                }
            }
        }
        return sample
    }

    /// Locates each pattern dot in the camera image.
    private static func findDots(in image: CVPixelBuffer, codes: [ImageMatch],
                                 dots: [Point2], dotRadius: Double) -> [ImageMatch] {
        guard !dots.isEmpty, codes.count >= 12, CVPixelBufferGetPlaneCount(image) >= 1,
              let rough = Homography.fit(from: codes.map(\.framebuffer), to: codes.map(\.image))
        else { return [] }
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        // Plane 0 of the camera's buffer is brightness alone, one byte per pixel.
        guard let base = CVPixelBufferGetBaseAddressOfPlane(image, 0) else { return [] }
        let grey = GreyImage(pixels: base.assumingMemoryBound(to: UInt8.self),
                             width: CVPixelBufferGetWidthOfPlane(image, 0),
                             height: CVPixelBufferGetHeightOfPlane(image, 0),
                             rowBytes: CVPixelBufferGetBytesPerRowOfPlane(image, 0))

        var found: [ImageMatch] = []
        for (index, dot) in dots.enumerated() {
            let guess = rough.apply(dot)
            let radius = max(guess.distance(to: rough.apply(Point2(dot.x + dotRadius, dot.y))),
                             guess.distance(to: rough.apply(Point2(dot.x, dot.y + dotRadius))))
            guard let centre = DotFinder.centre(in: grey, near: guess, radius: radius) else { continue }
            found.append(ImageMatch(markerID: 100 + index, cornerIndex: 0, framebuffer: dot, image: centre))
        }
        return found
    }

    /// Samples the depth map on a grid inside `box` (camera image pixels).
    private static func depthPoints(_ data: ARDepthData,
                                    box: (minX: Double, maxX: Double, minY: Double, maxY: Double),
                                    imageWidth: Double, imageHeight: Double,
                                    unproject: (Double, Double, Double) -> Vec3) -> [Vec3] {
        let map = data.depthMap
        guard CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_DepthFloat32 else { return [] }
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(map) else { return [] }
        let depthWidth = CVPixelBufferGetWidth(map)
        let depthHeight = CVPixelBufferGetHeight(map)
        let rowBytes = CVPixelBufferGetBytesPerRow(map)

        var confidenceBase: UnsafeMutableRawPointer?
        var confidenceRowBytes = 0
        if let confidence = data.confidenceMap {
            CVPixelBufferLockBaseAddress(confidence, .readOnly)
            confidenceBase = CVPixelBufferGetBaseAddress(confidence)
            confidenceRowBytes = CVPixelBufferGetBytesPerRow(confidence)
        }
        defer {
            if let confidence = data.confidenceMap {
                CVPixelBufferUnlockBaseAddress(confidence, .readOnly)
            }
        }

        var points: [Vec3] = []
        let columns = 30, rows = 18
        for row in 0..<rows {
            for column in 0..<columns {
                let u = box.minX + (box.maxX - box.minX) * (Double(column) + 0.5) / Double(columns)
                let v = box.minY + (box.maxY - box.minY) * (Double(row) + 0.5) / Double(rows)
                let dx = Int(u / imageWidth * Double(depthWidth))
                let dy = Int(v / imageHeight * Double(depthHeight))
                guard dx >= 0, dx < depthWidth, dy >= 0, dy < depthHeight else { continue }
                if let confidenceBase {
                    let level = confidenceBase.load(fromByteOffset: dy * confidenceRowBytes + dx, as: UInt8.self)
                    // 0 is low, 1 medium, 2 high. Low-confidence depth is often wrong on dark paint.
                    if level < 1 { continue }
                }
                let metres = Double(base.load(fromByteOffset: dy * rowBytes + dx * MemoryLayout<Float32>.size, as: Float32.self))
                guard metres.isFinite, metres > 0.3, metres < 8 else { continue }
                points.append(unproject(u, v, metres))
            }
        }
        return points
    }
}
