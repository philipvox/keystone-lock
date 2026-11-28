import XCTest
@testable import KeystoneCore

final class KeystoneCoreTests: XCTestCase {
    let spec = PanelSpec.xgimiHorizonPro
    let aspect = 16.0 / 9.0

    /// The corners that were stored on the Horizon Pro on 2026-11-27.
    let storedCorners = Quad(topLeft: Point2(828, 275), topRight: Point2(3750, 397),
                             bottomRight: Point2(3623, 1945), bottomLeft: Point2(877, 1982))

    // MARK: Building blocks

    func testHomographyFitRecoversAKnownMap() throws {
        let truth = Homography([1.2, 0.1, 30, -0.05, 0.9, 12, 0.0002, -0.0001, 1])
        let from = [Point2(0, 0), Point2(1920, 0), Point2(1920, 1080), Point2(0, 1080),
                    Point2(960, 540), Point2(300, 900)]
        let fitted = try XCTUnwrap(Homography.fit(from: from, to: from.map(truth.apply)))
        for p in [Point2(100, 100), Point2(1500, 700), Point2(960, 20)] {
            XCTAssertEqual(fitted.apply(p).distance(to: truth.apply(p)), 0, accuracy: 1e-6)
        }
    }

    func testHomographyInverseUndoesIt() throws {
        let h = Homography([1.2, 0.1, 30, -0.05, 0.9, 12, 0.0002, -0.0001, 1])
        let inverse = try XCTUnwrap(h.inverse())
        let p = Point2(640, 360)
        XCTAssertEqual(inverse.apply(h.apply(p)).distance(to: p), 0, accuracy: 1e-9)
    }

    func testHomographyFitRejectsPointsInALine() {
        let line = [Point2(0, 0), Point2(1, 1), Point2(2, 2), Point2(3, 3)]
        XCTAssertNil(Homography.fit(from: line, to: line))
    }

    func testPlaneFitFindsATiltedWallThroughNoiseAndStrays() throws {
        // A wall three metres away, turned 20 degrees.
        let angle = 20.0 * .pi / 180
        let normal = Vec3(sin(angle), 0, cos(angle))
        let right = Vec3(cos(angle), 0, -sin(angle))
        var rng = SeededGenerator(seed: 7)
        var points: [Vec3] = []
        for i in 0..<400 {
            let u = Double(i % 20) * 0.1 - 1
            let v = Double(i / 20) * 0.06 - 0.6
            let noise = Double.random(in: -0.003...0.003, using: &rng)
            points.append(Vec3(0, 0, -3) + right * u + Vec3.up * v + normal * noise)
        }
        // Stray depth samples, as LiDAR gives at edges.
        for i in 0..<20 { points.append(Vec3(Double(i) * 0.05, 0.2, -2.2)) }

        let plane = try XCTUnwrap(Plane.fitRobust(points))
        let alignment = abs(plane.normal.dot(normal))
        XCTAssertEqual(acos(min(1, alignment)) * 180 / .pi, 0, accuracy: 0.1)
        XCTAssertEqual(plane.distance(to: Vec3(0, 0, -3)), 0, accuracy: 0.002)
    }

    func testPlaneFitRejectsPointsInALine() {
        XCTAssertNil(Plane.fit([Vec3(0, 0, 0), Vec3(1, 0, 0), Vec3(2, 0, 0), Vec3(3, 0, 0)]))
    }

    func testWallFrameAxesMatchWhatAViewerSees() throws {
        // Wall straight ahead of a viewer at the origin who looks down -Z.
        let plane = Plane(point: Vec3(0, 1, -3), normal: Vec3(0, 0, -1))
        let frame = try XCTUnwrap(WallFrame(plane: plane, viewer: Vec3(0, 1, 0)))
        XCTAssertEqual(frame.normal.z, 1, accuracy: 1e-9)
        XCTAssertEqual(frame.right.x, 1, accuracy: 1e-9)
        XCTAssertEqual(frame.down.y, -1, accuracy: 1e-9)

        // A point up and to the viewer's right has positive x and negative y.
        let p = frame.project(Vec3(0.5, 1.4, -3))
        XCTAssertEqual(p.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(p.y, -0.4, accuracy: 1e-9)
        XCTAssertEqual(frame.leanDegrees, 0, accuracy: 1e-9)
    }

    func testWallFrameRefusesACeiling() {
        let ceiling = Plane(point: Vec3(0, 2.4, 0), normal: Vec3(0, -1, 0))
        XCTAssertNil(WallFrame(plane: ceiling, viewer: Vec3(0, 1, 0)))
    }

    func testRayHitsThePlaneWhereExpected() throws {
        let plane = Plane(point: Vec3(0, 0, -3), normal: Vec3(0, 0, 1))
        let hit = try XCTUnwrap(plane.intersect(origin: Vec3(0, 1, 0), direction: Vec3(0.1, 0, -1)))
        XCTAssertEqual(hit.x, 0.3, accuracy: 1e-9)
        XCTAssertEqual(hit.z, -3, accuracy: 1e-9)
        XCTAssertNil(plane.intersect(origin: Vec3(0, 1, 0), direction: Vec3(0, 0, 1)))
    }

    func testMedianIgnoresOneWildFrame() throws {
        let m = try XCTUnwrap(median([Vec3(1, 2, 3), Vec3(1.01, 2, 3), Vec3(0.99, 2, 3), Vec3(9, 9, 9)]))
        XCTAssertEqual(m.x, 1.005, accuracy: 1e-9)
        XCTAssertEqual(m.y, 2, accuracy: 1e-9)
    }

    // MARK: Largest rectangle

    func testLargestRectangleFillsAMatchingRectangle() throws {
        let r = try XCTUnwrap(Solver.largestRectangle(in: Quad(width: 16, height: 9), aspect: aspect))
        XCTAssertEqual(r.topLeft.distance(to: Point2(0, 0)), 0, accuracy: 1e-6)
        XCTAssertEqual(r.bottomRight.distance(to: Point2(16, 9)), 0, accuracy: 1e-6)
    }

    func testLargestRectangleInASquareIsFullWidth() throws {
        let r = try XCTUnwrap(Solver.largestRectangle(in: Quad(width: 10, height: 10), aspect: 2))
        XCTAssertEqual(r.topRight.x - r.topLeft.x, 10, accuracy: 1e-6)
        XCTAssertEqual(r.bottomLeft.y - r.topLeft.y, 5, accuracy: 1e-6)
    }

    func testLargestRectangleStaysInsideATrapezoidAndTouchesIt() throws {
        let trapezoid = Quad(topLeft: Point2(0, 0), topRight: Point2(20, 2),
                             bottomRight: Point2(18, 11), bottomLeft: Point2(1, 9))
        let r = try XCTUnwrap(Solver.largestRectangle(in: trapezoid, aspect: aspect))
        XCTAssertEqual((r.topRight.x - r.topLeft.x) / (r.bottomLeft.y - r.topLeft.y), aspect, accuracy: 1e-9)
        for corner in r.corners {
            XCTAssertTrue(isInside(corner, trapezoid, slack: 1e-6))
        }
        // Growing it by 1% must push a corner outside, or it was not the largest.
        let bigger = Solver.shrink(r, by: -0.01)
        XCTAssertFalse(bigger.corners.allSatisfy { isInside($0, trapezoid, slack: 1e-6) })
    }

    // MARK: The whole solve

    func testSolveMakesALevelSixteenByNineFromAnAngledProjector() throws {
        let throwMap = simulatedThrow(yawDegrees: 14, pitchDegrees: 9, rollDegrees: 2)
        let observations = try measure(throwMap: throwMap, corners: storedCorners)

        let solution = try Solver.solve(observations: observations, currentCorners: storedCorners, spec: spec)

        // Corners stay on the panel and on the firmware's step grid.
        for (corner, start) in zip(solution.corners.corners, storedCorners.corners) {
            XCTAssertTrue((0...spec.panelWidth).contains(corner.x))
            XCTAssertTrue((0...spec.panelHeight).contains(corner.y))
            XCTAssertEqual(((corner.x - start.x) / spec.stepX).rounded(), (corner.x - start.x) / spec.stepX, accuracy: 1e-9)
            XCTAssertEqual(((corner.y - start.y) / spec.stepY).rounded(), (corner.y - start.y) / spec.stepY, accuracy: 1e-9)
        }

        // Apply the corners in the simulation and measure again.
        let after = try Solver.assess(observations: measure(throwMap: throwMap, corners: solution.corners), spec: spec)
        XCTAssertEqual(after.levelDegrees, 0, accuracy: 0.15)
        XCTAssertEqual(after.squarenessDegrees, 0, accuracy: 0.2)
        XCTAssertEqual(after.aspectErrorPercent, 0, accuracy: 0.3)
        XCTAssertEqual(solution.predicted.levelDegrees, after.levelDegrees, accuracy: 1e-6)

        // The uncorrected picture was clearly off, so the test means something.
        let before = try Solver.assess(observations: observations, spec: spec)
        XCTAssertGreaterThan(before.squarenessDegrees, 1)
    }

    func testSolveGivesTheSameAnswerWhateverCorrectionWasActive() throws {
        let throwMap = simulatedThrow(yawDegrees: -10, pitchDegrees: 12, rollDegrees: -1)
        let fromStored = try Solver.solve(observations: measure(throwMap: throwMap, corners: storedCorners),
                                          currentCorners: storedCorners, spec: spec, fit: .largest)
        let fromNone = try Solver.solve(observations: measure(throwMap: throwMap, corners: spec.fullPanel),
                                        currentCorners: spec.fullPanel, spec: spec, fit: .largest)
        for (a, b) in zip(fromStored.exactCorners.corners, fromNone.exactCorners.corners) {
            XCTAssertEqual(a.distance(to: b), 0, accuracy: 1e-3)
        }
    }

    func testSolveToleratesMillimetreMeasurementNoise() throws {
        let throwMap = simulatedThrow(yawDegrees: 14, pitchDegrees: 9, rollDegrees: 2)
        var rng = SeededGenerator(seed: 11)
        let noisy = try measure(throwMap: throwMap, corners: storedCorners).map { o in
            Observation(framebuffer: o.framebuffer,
                        wall: o.wall + Point2(Double.random(in: -0.002...0.002, using: &rng),
                                              Double.random(in: -0.002...0.002, using: &rng)))
        }
        let solution = try Solver.solve(observations: noisy, currentCorners: storedCorners, spec: spec)
        let after = try Solver.assess(observations: measure(throwMap: throwMap, corners: solution.corners), spec: spec)
        XCTAssertLessThan(after.levelDegrees, 0.4)
        XCTAssertLessThan(abs(after.aspectErrorPercent), 0.8)
    }

    func testSolveKeepsTheTargetInsideTheLitArea() throws {
        let throwMap = simulatedThrow(yawDegrees: 20, pitchDegrees: -8, rollDegrees: 3)
        let solution = try Solver.solve(observations: measure(throwMap: throwMap, corners: storedCorners),
                                        currentCorners: storedCorners, spec: spec, fit: .largest, inset: 0.01)
        for corner in solution.target.corners {
            XCTAssertTrue(isInside(corner, solution.litArea, slack: 1e-6))
        }
    }

    func testSolveKeepsThePictureWhereItIsAndAboutItsSize() throws {
        let throwMap = simulatedThrow(yawDegrees: 14, pitchDegrees: 9, rollDegrees: 2)
        let solution = try Solver.solve(observations: measure(throwMap: throwMap, corners: storedCorners),
                                        currentCorners: storedCorners, spec: spec)

        func centre(_ q: Quad) -> Point2 {
            Point2(q.corners.reduce(0) { $0 + $1.x } / 4, q.corners.reduce(0) { $0 + $1.y } / 4)
        }
        func area(_ q: Quad) -> Double {
            let c = q.corners
            return abs((0..<4).reduce(0.0) { $0 + c[$1].x * c[($1 + 1) % 4].y - c[($1 + 1) % 4].x * c[$1].y }) / 2
        }
        let width = solution.target.topLeft.distance(to: solution.target.topRight)

        // Same place: the centre moves by less than 1% of the picture's width.
        XCTAssertLessThan(centre(solution.target).distance(to: centre(solution.currentOnWall)), width * 0.01)
        // About the same size: within 10% by area, and far smaller than filling the lit area.
        XCTAssertEqual(area(solution.target) / area(solution.currentOnWall), 1, accuracy: 0.1)
        let largest = try Solver.solve(observations: measure(throwMap: throwMap, corners: storedCorners),
                                       currentCorners: storedCorners, spec: spec, fit: .largest)
        XCTAssertLessThan(area(solution.target), area(largest.target) * 0.8)
        // And still a level 16:9 picture once applied.
        let after = try Solver.assess(observations: measure(throwMap: throwMap, corners: solution.corners), spec: spec)
        XCTAssertEqual(after.levelDegrees, 0, accuracy: 0.15)
        XCTAssertEqual(after.aspectErrorPercent, 0, accuracy: 0.3)
    }

    func testRunningItTwiceChangesNothingTheSecondTime() throws {
        let throwMap = simulatedThrow(yawDegrees: 14, pitchDegrees: 9, rollDegrees: 2)
        let first = try Solver.solve(observations: measure(throwMap: throwMap, corners: storedCorners),
                                     currentCorners: storedCorners, spec: spec)
        let second = try Solver.solve(observations: measure(throwMap: throwMap, corners: first.corners),
                                      currentCorners: first.corners, spec: spec)
        for (a, b) in zip(first.corners.corners, second.corners.corners) {
            XCTAssertLessThanOrEqual(abs(a.x - b.x), spec.stepX)
            XCTAssertLessThanOrEqual(abs(a.y - b.y), spec.stepY)
        }
    }

    func testKeepCurrentShrinksToFitWhenThePictureReachesPastTheLitArea() throws {
        let lit = Quad(width: 16, height: 9)
        // A picture as wide as the lit area but twice as tall cannot keep its size.
        let picture = Quad(topLeft: Point2(0, -4.5), topRight: Point2(16, -4.5),
                           bottomRight: Point2(16, 13.5), bottomLeft: Point2(0, 13.5))
        let r = try XCTUnwrap(Solver.rectangle(matching: picture, aspect: aspect, inside: lit))
        XCTAssertEqual(r.topRight.x - r.topLeft.x, 16, accuracy: 1e-6)
        XCTAssertEqual(r.bottomLeft.y - r.topLeft.y, 9, accuracy: 1e-6)
    }

    func testSolveReportsAMirroredPicture() throws {
        let throwMap = simulatedThrow(yawDegrees: 5, pitchDegrees: 5, rollDegrees: 0)
        let mirrored = try measure(throwMap: throwMap, corners: spec.fullPanel).map {
            Observation(framebuffer: $0.framebuffer, wall: Point2(-$0.wall.x, $0.wall.y))
        }
        XCTAssertThrowsError(try Solver.solve(observations: mirrored, currentCorners: spec.fullPanel, spec: spec)) {
            XCTAssertEqual($0 as? SolveError, .mirrored)
        }
    }

    func testSolveNeedsFourPoints() {
        let three = (0..<3).map { Observation(framebuffer: Point2(Double($0), 0), wall: Point2(Double($0), 0)) }
        XCTAssertThrowsError(try Solver.solve(observations: three, currentCorners: spec.fullPanel, spec: spec)) {
            XCTAssertEqual($0 as? SolveError, .tooFewPoints)
        }
    }

    func testSnapNeverLeavesThePanel() {
        XCTAssertEqual(Solver.snap(3845, from: 3750, step: 6, limit: 3840), 3840)
        XCTAssertEqual(Solver.snap(-4, from: 828, step: 6, limit: 3840), 0)
        XCTAssertEqual(Solver.snap(831.1, from: 828, step: 6, limit: 3840), 834)
    }

    // MARK: Matching detections to the pattern

    private func gridMarkers() -> [Marker] {
        (0..<9).map { id in
            let x = 80 + Double(id % 3) * 775
            let y = 80 + Double(id / 3) * 355
            return Marker(id: id, corners: [Point2(x, y), Point2(x + 210, y), Point2(x + 210, y + 210), Point2(x, y + 210)])
        }
    }

    func testMatchingPairsCornersHoweverTheDetectorOrderedThem() {
        let markers = gridMarkers()
        // A camera view that is tilted, and rotated by nearly a quarter turn.
        let view = Homography([0.05, -0.62, 900, 0.6, 0.04, 120, 0.00004, -0.00003, 1])
        let detections = markers.map { m -> Detection in
            let seen = m.corners.map(view.apply)
            // Hand the corners over starting from a different one each time.
            let shift = m.id % 4
            return Detection(id: m.id, corners: Array(seen[shift...] + seen[..<shift]))
        }
        let matches = Matching.match(markers: markers, detections: detections)
        XCTAssertEqual(matches.count, 36)
        for match in matches {
            XCTAssertEqual(match.image.distance(to: view.apply(match.framebuffer)), 0, accuracy: 1e-9)
        }
    }

    func testMatchingNeedsFourCodesAndIgnoresUnknownOnes() {
        let markers = gridMarkers()
        let three = markers.prefix(3).map { Detection(id: $0.id, corners: $0.corners) }
        XCTAssertTrue(Matching.match(markers: markers, detections: Array(three)).isEmpty)

        var five = markers.prefix(5).map { Detection(id: $0.id, corners: $0.corners) }
        five.append(Detection(id: 42, corners: markers[0].corners))
        five.append(five[0])  // the same code reported twice
        XCTAssertEqual(Matching.match(markers: markers, detections: five).count, 20)
    }

    // MARK: From camera frames to wall positions

    func testMeasurementPlacesCornersOnTheWallFromMovingCameraFrames() throws {
        // A wall turned 12 degrees, 3.2 metres from where the phone starts.
        let angle = 12.0 * .pi / 180
        let normal = Vec3(sin(angle), 0, cos(angle))
        let right = Vec3(cos(angle), 0, -sin(angle))
        let wallPoint = Vec3(0, 1.2, -3.2)
        func onWall(_ x: Double, _ y: Double) -> Vec3 { wallPoint + right * x + Vec3.up * -y }

        // Pattern corners at known wall positions (metres, x right, y down).
        let truth: [(match: ImageMatch, place: Point2)] = (0..<9).flatMap { id -> [(ImageMatch, Point2)] in
            let x = -0.9 + Double(id % 3) * 0.8
            let y = -0.5 + Double(id / 3) * 0.45
            let offsets = [Point2(0, 0), Point2(0.2, 0), Point2(0.2, 0.2), Point2(0, 0.2)]
            return offsets.enumerated().map { index, o in
                (ImageMatch(markerID: id, cornerIndex: index,
                            framebuffer: Point2(Double(id * 10 + index), Double(id)), image: Point2(0, 0)),
                 Point2(x + o.x, y + o.y))
            }
        }

        var rng = SeededGenerator(seed: 3)
        var measurement = Measurement()
        for frame in 0..<12 {
            // The phone drifts about as a hand does.
            let camera = Vec3(Double(frame) * 0.03 - 0.15, 1.3 + Double(frame % 3) * 0.02, 0.1)
            let matches = truth.map { item -> (match: ImageMatch, ray: Ray) in
                let target = onWall(item.place.x, item.place.y)
                let jitter = Vec3(Double.random(in: -0.0005...0.0005, using: &rng),
                                  Double.random(in: -0.0005...0.0005, using: &rng), 0)
                return (item.match, Ray(origin: camera, direction: (target - camera).normalized + jitter))
            }
            let depth = (0..<300).map { i -> Vec3 in
                onWall(Double(i % 20) * 0.1 - 1, Double(i / 20) * 0.08 - 0.6)
                    + normal * Double.random(in: -0.006...0.006, using: &rng)
            }
            measurement.add(matches: matches, depth: depth, camera: camera)
        }

        let result = try measurement.result()
        XCTAssertEqual(result.observations.count, 36)
        XCTAssertEqual(result.distance, 3.2, accuracy: 0.15)
        XCTAssertLessThan(result.wallRoughness, 0.006)

        // Distances between measured corners must match the truth to a few millimetres.
        // The wall frame's origin is arbitrary, so compare differences, not positions.
        let byPoint = Dictionary(uniqueKeysWithValues: result.observations.map { ("\($0.framebuffer.x),\($0.framebuffer.y)", $0.wall) })
        let first = truth[0]
        let firstSeen = try XCTUnwrap(byPoint["\(first.match.framebuffer.x),\(first.match.framebuffer.y)"])
        for item in truth {
            let seen = try XCTUnwrap(byPoint["\(item.match.framebuffer.x),\(item.match.framebuffer.y)"])
            let expected = item.place - first.place
            XCTAssertEqual((seen - firstSeen).distance(to: expected), 0, accuracy: 0.006)
        }
    }

    func testMeasurementFailsClearlyWithoutAWallOrOnACeiling() {
        var empty = Measurement()
        empty.add(matches: [], depth: [], camera: Vec3(0, 1, 0))
        XCTAssertThrowsError(try empty.result()) { XCTAssertEqual($0 as? MeasureError, .noWall) }

        var ceiling = Measurement()
        let points = (0..<400).map { Vec3(Double($0 % 20) * 0.1, 2.4, Double($0 / 20) * 0.1) }
        ceiling.add(matches: [], depth: points, camera: Vec3(0, 1, 0))
        XCTAssertThrowsError(try ceiling.result()) { XCTAssertEqual($0 as? MeasureError, .notAWall) }
    }

    // MARK: Finding dot centres

    /// A soft-edged dot on a dark ground with a brightness slope, as a camera would see it.
    private func dotImage(centre: Point2, radius: Double, gain: Double, extra: ((Int, Int) -> Double)? = nil) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: 100 * 80)
        for y in 0..<80 {
            for x in 0..<100 {
                let d = Point2(Double(x) + 0.5, Double(y) + 0.5).distance(to: centre)
                // Bright core with a wide soft skirt, which is what bloom looks like.
                let dot = gain * exp(-pow(d / radius, 2) * 0.9)
                let ground = 12 + Double(x) * 0.05
                let value = ground + dot + (extra?(x, y) ?? 0)
                pixels[y * 100 + x] = UInt8(max(0, min(255, value)))
            }
        }
        return pixels
    }

    private func find(_ pixels: [UInt8], near guess: Point2, radius: Double) -> Point2? {
        pixels.withUnsafeBufferPointer { buffer in
            DotFinder.centre(in: GreyImage(pixels: buffer.baseAddress!, width: 100, height: 80, rowBytes: 100),
                             near: guess, radius: radius)
        }
    }

    func testDotCentreIsFoundToAFractionOfAPixel() throws {
        let truth = Point2(50.3, 40.7)
        let found = try XCTUnwrap(find(dotImage(centre: truth, radius: 6, gain: 150), near: Point2(53, 38), radius: 6))
        XCTAssertEqual(found.distance(to: truth), 0, accuracy: 0.1)
    }

    func testDotCentreDoesNotMoveWhenTheDotBloomsAndSaturates() throws {
        let truth = Point2(47.6, 39.2)
        // Three times overexposed: the core clips at 255 and the skirt swells.
        let found = try XCTUnwrap(find(dotImage(centre: truth, radius: 6, gain: 700), near: Point2(48, 40), radius: 6))
        XCTAssertEqual(found.distance(to: truth), 0, accuracy: 0.15)
    }

    func testDotFinderRefusesAnEmptyPatchAndANeighbourInTheWindow() {
        XCTAssertNil(find(dotImage(centre: Point2(50, 40), radius: 6, gain: 0), near: Point2(50, 40), radius: 6))
        // A bright block reaching into the search window would drag the centre toward it.
        let crowded = dotImage(centre: Point2(50, 40), radius: 6, gain: 150) { x, _ in x > 62 ? 150 : 0 }
        XCTAssertNil(find(crowded, near: Point2(50, 40), radius: 6))
    }

    func testSpreadIsNearZeroForAFlatProjectionAndGrowsWithNoise() throws {
        let throwMap = simulatedThrow(yawDegrees: 14, pitchDegrees: 9, rollDegrees: 2)
        let clean = try measure(throwMap: throwMap, corners: storedCorners)
        XCTAssertEqual(try XCTUnwrap(Solver.spread(of: clean)), 0, accuracy: 1e-6)
        var rng = SeededGenerator(seed: 5)
        let noisy = clean.map { Observation(framebuffer: $0.framebuffer,
                                            wall: $0.wall + Point2(Double.random(in: -0.004...0.004, using: &rng),
                                                                   Double.random(in: -0.004...0.004, using: &rng))) }
        let spread = try XCTUnwrap(Solver.spread(of: noisy))
        XCTAssertGreaterThan(spread, 0.001)
        XCTAssertLessThan(spread, 0.006)
    }

    // MARK: Placing the picture by hand

    func testSolveGivesThePictureTheTiltAsked() throws {
        let throwMap = simulatedThrow(yawDegrees: 14, pitchDegrees: 9, rollDegrees: 2)
        let solution = try Solver.solve(observations: measure(throwMap: throwMap, corners: storedCorners),
                                        currentCorners: storedCorners, spec: spec, tiltDegrees: 1.5)
        let after = try Solver.assess(observations: measure(throwMap: throwMap, corners: solution.corners),
                                      spec: spec, wantedTilt: 1.5)
        XCTAssertEqual(after.tiltDegrees, 1.5, accuracy: 0.15)
        XCTAssertEqual(after.levelDegrees, 0, accuracy: 0.15)
        XCTAssertEqual(after.squarenessDegrees, 0, accuracy: 0.2)
        XCTAssertEqual(after.aspectErrorPercent, 0, accuracy: 0.3)
        // Against plain gravity the same picture reads as tilted, as it should.
        let againstGravity = try Solver.assess(observations: measure(throwMap: throwMap, corners: solution.corners), spec: spec)
        XCTAssertGreaterThan(againstGravity.levelDegrees, 1.2)
    }

    func testNudgingMovesGrowsAndTurnsThePictureWithoutMeasuringAgain() throws {
        let throwMap = simulatedThrow(yawDegrees: 14, pitchDegrees: 9, rollDegrees: 2)
        let solution = try Solver.solve(observations: measure(throwMap: throwMap, corners: storedCorners),
                                        currentCorners: storedCorners, spec: spec)
        var placement = solution.placement
        placement.width *= 0.95
        placement.centre.x += 0.02
        placement.tiltDegrees = -0.8

        let corners = try Solver.place(placement, panelToWall: solution.panelToWall,
                                       currentCorners: solution.corners, spec: spec)
        let onWall = corners.map(throwMap.apply)
        let quality = Quality(of: onWall, aspect: aspect, wantedTilt: -0.8)
        XCTAssertEqual(quality.tiltDegrees, -0.8, accuracy: 0.15)
        XCTAssertEqual(quality.squarenessDegrees, 0, accuracy: 0.2)
        XCTAssertEqual(quality.aspectErrorPercent, 0, accuracy: 0.3)
        XCTAssertEqual(onWall.topLeft.distance(to: onWall.topRight), placement.width, accuracy: placement.width * 0.005)
        let centreX = onWall.corners.reduce(0) { $0 + $1.x } / 4
        XCTAssertEqual(centreX, placement.centre.x, accuracy: 0.005)
    }

    func testPlacingPastTheLitAreaIsRefused() throws {
        let throwMap = simulatedThrow(yawDegrees: 14, pitchDegrees: 9, rollDegrees: 2)
        let solution = try Solver.solve(observations: measure(throwMap: throwMap, corners: storedCorners),
                                        currentCorners: storedCorners, spec: spec)
        var huge = solution.placement
        huge.width *= 3
        XCTAssertThrowsError(try Solver.place(huge, panelToWall: solution.panelToWall,
                                              currentCorners: solution.corners, spec: spec)) {
            XCTAssertEqual($0 as? SolveError, .outOfReach)
        }
    }

    func testThrowReportDescribesTheUncorrectedPicture() {
        // Right edge taller, top wider, and turned a little clockwise.
        let lit = Quad(topLeft: Point2(0, 0), topRight: Point2(2.2, -0.03),
                       bottomRight: Point2(2.1, 1.25), bottomLeft: Point2(0.1, 1.1))
        let report = ThrowReport(litArea: lit)
        XCTAssertGreaterThan(report.rightVersusLeftPercent, 10)
        XCTAssertGreaterThan(report.topVersusBottomPercent, 5)
        XCTAssertEqual(Quality(of: Quad(width: 16, height: 9), aspect: aspect).tiltDegrees, 0, accuracy: 1e-9)
    }

    // MARK: Simulation helpers

    /// Panel coordinates to wall coordinates for a pinhole projector three
    /// metres from a wall and turned away from square by the given angles.
    private func simulatedThrow(yawDegrees: Double, pitchDegrees: Double, rollDegrees: Double) -> Homography {
        let yaw = yawDegrees * .pi / 180
        let pitch = pitchDegrees * .pi / 180
        let roll = rollDegrees * .pi / 180
        let focal = 2.6 * spec.panelWidth / 2  // roughly a 1.3:1 throw ratio
        let projector = Vec3(0, 1, 0)
        let wall = Plane(point: Vec3(0, 0, -3), normal: Vec3(0, 0, 1))
        let frame = WallFrame(plane: wall, viewer: projector)!

        func rotate(_ v: Vec3) -> Vec3 {
            // Roll about the lens axis, then pitch up, then yaw sideways.
            let r = Vec3(v.x * cos(roll) - v.y * sin(roll), v.x * sin(roll) + v.y * cos(roll), v.z)
            let p = Vec3(r.x, r.y * cos(pitch) - r.z * sin(pitch), r.y * sin(pitch) + r.z * cos(pitch))
            return Vec3(p.x * cos(yaw) + p.z * sin(yaw), p.y, -p.x * sin(yaw) + p.z * cos(yaw))
        }

        let panel = spec.fullPanel.corners
        let onWall = panel.map { corner -> Point2 in
            let ray = rotate(Vec3((corner.x - spec.panelWidth / 2) / focal,
                                  -(corner.y - spec.panelHeight / 2) / focal, -1))
            return frame.project(wall.intersect(origin: projector, direction: ray)!)
        }
        return Homography.fit(from: panel, to: onWall)!
    }

    /// What the phone would measure: a 3x3 grid of square markers, four corners each.
    private func measure(throwMap: Homography, corners: Quad) throws -> [Observation] {
        let keystone = try XCTUnwrap(Homography.rectToQuad(width: spec.framebufferWidth,
                                                           height: spec.framebufferHeight, quad: corners))
        var result: [Observation] = []
        let size = 200.0
        for row in 0..<3 {
            for column in 0..<3 {
                let x = 60 + Double(column) * (spec.framebufferWidth - 120 - size) / 2
                let y = 60 + Double(row) * (spec.framebufferHeight - 120 - size) / 2
                for p in [Point2(x, y), Point2(x + size, y), Point2(x + size, y + size), Point2(x, y + size)] {
                    result.append(Observation(framebuffer: p, wall: throwMap.apply(keystone.apply(p))))
                }
            }
        }
        return result
    }

    private func isInside(_ p: Point2, _ quad: Quad, slack: Double) -> Bool {
        let c = quad.corners
        var sign = 0.0
        for i in 0..<4 {
            let a = c[i]
            let b = c[(i + 1) % 4]
            let cross = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
            if abs(cross) <= slack * max(1, a.distance(to: b)) { continue }
            if sign == 0 { sign = cross > 0 ? 1 : -1 }
            if (cross > 0 ? 1.0 : -1.0) != sign { return false }
        }
        return true
    }
}

/// A small fixed-seed generator so noisy tests give the same result every run.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 | 1 }

    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}
