import ARKit
import Combine
import KeystoneCore

/// Runs the calibration: find the pattern, connect to the projector, measure
/// the wall, work out the corners, apply them, and measure again to check.
///
/// ARKit calls the delegate on the main thread, and every published value is
/// changed on the main thread. Frame analysis runs on a background queue.
final class Calibrator: NSObject, ObservableObject, ARSessionDelegate {
    enum Phase: Equatable {
        /// Looking for the pattern.
        case searching
        /// Connected to the projector and waiting for the person to start.
        case ready
        case measuring(Double)
        /// Corners worked out, waiting for the go-ahead.
        case solved
        case applying
        /// Corners applied, measuring again to check them.
        case checking(Double)
        case done
    }

    static let framesNeeded = 24

    /// One tap of a hand adjustment.
    enum Nudge {
        case bigger, smaller, left, right, up, down, clockwise, anticlockwise, levelToGravity
    }

    @Published private(set) var phase: Phase = .searching
    @Published private(set) var markersInView = 0
    @Published private(set) var trackingIsGood = false
    @Published private(set) var projectorName: String?
    @Published private(set) var canRestore = false
    /// The picture as it is now, before any change.
    @Published private(set) var before: Quality?
    /// What the picture should be after applying.
    @Published private(set) var predicted: Quality?
    /// What the picture measured as after applying.
    @Published private(set) var after: Quality?
    @Published private(set) var diagonalInches: Double?
    @Published private(set) var wallDistance: Double?
    @Published private(set) var note: String?
    /// How many pattern points the last measurement used, and how closely they agreed.
    @Published private(set) var pointsUsed: Int?
    @Published private(set) var spreadMillimetres: Double?
    @Published var problem: String?
    /// Tilt the picture is set to, against gravity. Positive is clockwise.
    /// Kept between launches, so a screen that hangs a little crooked only
    /// has to be matched once.
    @Published private(set) var tiltDegrees = UserDefaults.standard.double(forKey: "tiltDegrees")
    /// How far the wall leans from vertical.
    @Published private(set) var wallLean: Double?
    /// What the projector does to the picture before any correction.
    @Published private(set) var throwReport: ThrowReport?
    /// True once a measurement exists that hand adjustments can build on.
    @Published private(set) var canAdjust = false
    /// True from the first tap of a hand adjustment until the projector has caught up.
    @Published private(set) var adjusting = false
    /// How far along a long corner move is, 0 to 1, when the projector reports it.
    @Published private(set) var moveProgress: Double?

    let session = ARSession()
    let hasLiDAR = ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)

    private let work = DispatchQueue(label: "dev.keystonelock.frames", qos: .userInitiated)
    private var analysing = false
    private var connecting = false
    private var client: ProjectorClient?
    private var markers: [Marker] = []
    private var dots: [Point2] = []
    private var dotRadius = 14.0
    private var refineRounds = 0
    /// The projector's raw throw from the last measurement, and where the picture is on the wall.
    private var panelToWall: Homography?
    private var placement: Placement?
    private var appliedPlacement: Placement?
    private var pendingAdjustment: DispatchWorkItem?
    /// A hand adjustment is on its way to the projector.
    private var moving = false
    /// The projector app can keep its keystone screen open between moves.
    private var supportsHold = false
    private var spec = PanelSpec.xgimiHorizonPro
    private var currentCorners: Quad?
    private var measurement = Measurement()
    private var solution: Solution?

    override init() {
        super.init()
        session.delegate = self
    }

    func start() {
        let configuration = ARWorldTrackingConfiguration()
        // Gravity alignment makes world +Y point straight up, which is what "level" is measured against.
        configuration.worldAlignment = .gravity
        configuration.planeDetection = [.vertical]
        if hasLiDAR {
            configuration.frameSemantics.insert(.sceneDepth)
        }
        session.run(configuration)
        darkenExposure()
        // A calibration is mostly holding the phone still, which looks idle to iOS.
        UIApplication.shared.isIdleTimerDisabled = true
    }

    /// The pattern is bright marks on a dark wall, so the camera's automatic
    /// exposure brightens the whole frame and blows the marks out. Asking for
    /// two stops less keeps them closer to their true size.
    private func darkenExposure() {
        guard let device = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera else { return }
        do {
            try device.lockForConfiguration()
            let bias = max(device.minExposureTargetBias, -2)
            device.setExposureTargetBias(bias, completionHandler: nil)
            device.unlockForConfiguration()
        } catch {
            // Not fatal. Dot centres hold up under overexposure anyway.
        }
    }

    func pause() {
        session.pause()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: Actions

    func measure() {
        problem = nil
        note = nil
        after = nil
        refineRounds = 0
        measurement = Measurement()
        showPattern()
        phase = .measuring(0)
    }

    func apply() {
        guard let solution, let client else { return }
        problem = nil
        phase = .applying
        Task { @MainActor in
            do {
                let state = try await self.watched(client) { try await client.setCorners(solution.corners) }
                self.adopt(state)
                if state.exact == false {
                    self.note = "The projector stopped one or more corners short of the target. That is its own limit on how far a corner may move."
                }
                self.measurement = Measurement()
                self.phase = .checking(0)
            } catch {
                self.problem = error.localizedDescription
                self.phase = .solved
            }
        }
    }

    func restore() {
        guard let client else { return }
        problem = nil
        phase = .applying
        Task { @MainActor in
            do {
                self.adopt(try await self.watched(client) { try await client.restore() })
                self.before = nil
                self.predicted = nil
                self.after = nil
                self.canAdjust = false
                self.placement = nil
                self.note = "The corners from before the first calibration are back."
            } catch {
                self.problem = error.localizedDescription
            }
            self.phase = .ready
        }
    }

    // MARK: Frames

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let good: Bool
        if case .normal = frame.camera.trackingState { good = true } else { good = false }
        if good != trackingIsGood { trackingIsGood = good }
        guard !analysing else { return }

        let collecting: Bool
        switch phase {
        case .measuring, .checking: collecting = good
        default: collecting = false
        }
        analysing = true
        let markers = self.markers
        let dots = self.dots
        let dotRadius = self.dotRadius
        work.async { [weak self] in
            let sample = FrameProcessor.process(frame: frame, markers: markers, dots: dots,
                                                dotRadius: dotRadius, wantGeometry: collecting)
            DispatchQueue.main.async {
                self?.analysing = false
                self?.consume(sample, collecting: collecting)
            }
        }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        if (error as? ARError)?.code == .cameraUnauthorized {
            problem = "Keystone Lock needs the camera to see the pattern. Allow it in the iPhone's Settings, under Privacy & Security, Camera."
        } else {
            problem = error.localizedDescription
        }
    }

    /// Runs a move while asking the projector how far along it is.
    @MainActor
    private func watched(_ client: ProjectorClient,
                         _ move: () async throws -> ProjectorState) async throws -> ProjectorState {
        moveProgress = nil
        let watcher = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 400_000_000)
                let state = try? await client.state()
                guard !Task.isCancelled else { return }
                if let percent = state?.progress, percent >= 0 {
                    self?.moveProgress = Double(percent) / 100
                }
            }
        }
        defer {
            watcher.cancel()
            moveProgress = nil
        }
        return try await move()
    }

    /// Asks the projector to put the pattern back if a hand adjustment left
    /// its keystone screen open.
    private func showPattern() {
        pendingAdjustment?.cancel()
        guard supportsHold, let client else { return }
        Task { _ = try? await client.release() }
    }

    private func consume(_ sample: FrameSample, collecting: Bool) {
        if sample.markerIDs.count != markersInView { markersInView = sample.markerIDs.count }

        // The token changes each time the projector app is opened, so a
        // pattern that names a different one means the old connection is dead.
        if !connecting, let payload = sample.connectionPayload,
           let found = ProjectorClient(payload: payload), found != client {
            connect(found)
        }

        guard collecting, sample.matches.count >= 16 else { return }
        guard sample.depth.count >= 50 || sample.detectedWall != nil else { return }
        measurement.add(matches: sample.matches, depth: sample.depth,
                        camera: sample.camera, detectedPlane: sample.detectedWall)
        let fraction = Double(measurement.frames) / Double(Self.framesNeeded)

        switch phase {
        case .measuring:
            if fraction >= 1 { finishMeasuring() } else { phase = .measuring(fraction) }
        case .checking:
            if fraction >= 1 { finishChecking() } else { phase = .checking(fraction) }
        default:
            break
        }
    }

    private func connect(_ found: ProjectorClient) {
        connecting = true
        Task { @MainActor in
            defer { self.connecting = false }
            do {
                let state = try await found.state()
                guard state.app == "keystone-lock", state.status == "ready" else {
                    self.problem = state.message
                    return
                }
                self.client = found
                self.adopt(state)
                self.projectorName = "\(state.model), firmware \(state.firmware)"
                self.problem = nil
                if self.phase == .searching { self.phase = .ready }
            } catch {
                self.problem = error.localizedDescription
            }
        }
    }

    private func adopt(_ state: ProjectorState) {
        if !state.patternMarkers.isEmpty { markers = state.patternMarkers }
        if !state.patternDots.isEmpty { dots = state.patternDots }
        if let radius = state.dotRadius { dotRadius = radius }
        if let spec = state.spec { self.spec = spec }
        supportsHold = state.api >= 3
        currentCorners = state.cornerQuad
        if let now = state.cornerQuad, let saved = state.restoreQuad {
            canRestore = now != saved
        }
    }

    // MARK: Results

    private func finishMeasuring() {
        guard let currentCorners else {
            fail("The projector has not reported its current corners.")
            return
        }
        do {
            let result = try measurement.result()
            record(result)
            let solved = try Solver.solve(observations: result.observations, currentCorners: currentCorners,
                                          spec: spec, fit: .keepCurrent, tiltDegrees: tiltDegrees)
            solution = solved
            remember(solved)
            wallLean = result.wall.leanDegrees
            before = try Solver.assess(observations: result.observations, spec: spec, wantedTilt: tiltDegrees)
            predicted = solved.predicted
            wallDistance = result.distance
            let width = solved.target.topLeft.distance(to: solved.target.topRight)
            let height = solved.target.topLeft.distance(to: solved.target.bottomLeft)
            diagonalInches = (width * width + height * height).squareRoot() / 0.0254
            phase = .solved
        } catch {
            fail(Self.explain(error))
        }
    }

    private func finishChecking() {
        do {
            let result = try measurement.result()
            record(result)
            wallLean = result.wall.leanDegrees
            let measured = try Solver.assess(observations: result.observations, spec: spec, wantedTilt: tiltDegrees)
            after = measured

            // If the result is visibly short of square, correct from this fresh
            // measurement and check again. Twice at most, so it cannot loop.
            let short = measured.levelDegrees > 0.12 || measured.squarenessDegrees > 0.15
                || abs(measured.aspectErrorPercent) > 0.3
            if short, refineRounds < 2, let currentCorners,
               let again = try? Solver.solve(observations: result.observations, currentCorners: currentCorners,
                                             spec: spec, fit: .keepCurrent, tiltDegrees: tiltDegrees),
               again.corners != currentCorners {
                refineRounds += 1
                solution = again
                remember(again)
                predicted = again.predicted
                apply()
                return
            }
            phase = .done
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            problem = Self.explain(error)
            phase = .done
        }
    }

    private func remember(_ solved: Solution) {
        panelToWall = solved.panelToWall
        placement = solved.placement
        appliedPlacement = solved.placement
        throwReport = ThrowReport(litArea: solved.litArea)
        canAdjust = true
    }

    // MARK: Adjusting by hand

    /// Changes the picture a little. Taps are gathered for a moment and sent
    /// as one move, and taps made while a move is under way go out in the next.
    func nudge(_ nudge: Nudge) {
        guard phase == .done, var next = placement else { return }
        problem = nil
        switch nudge {
        case .bigger: next.width *= 1.01
        case .smaller: next.width /= 1.01
        case .left: next.centre.x -= next.width * 0.005
        case .right: next.centre.x += next.width * 0.005
        case .up: next.centre.y -= next.width * 0.005
        case .down: next.centre.y += next.width * 0.005
        case .clockwise: next.tiltDegrees += 0.1
        case .anticlockwise: next.tiltDegrees -= 0.1
        case .levelToGravity: next.tiltDegrees = 0
        }
        placement = next
        tiltDegrees = next.tiltDegrees
        UserDefaults.standard.set(next.tiltDegrees, forKey: "tiltDegrees")
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        adjusting = true

        pendingAdjustment?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.applyPlacement() }
        pendingAdjustment = work
        // A held keystone screen makes each move quick, so there is less to gain by waiting.
        DispatchQueue.main.asyncAfter(deadline: .now() + (supportsHold ? 0.35 : 0.9), execute: work)
    }

    private func applyPlacement() {
        // A move in flight picks up the newest placement when it lands.
        guard !moving else { return }
        guard phase == .done, let client, let placement, let panelToWall, let currentCorners else {
            adjusting = false
            return
        }
        let corners: Quad
        do {
            corners = try Solver.place(placement, panelToWall: panelToWall, currentCorners: currentCorners, spec: spec)
        } catch {
            stepBack()
            problem = "That is past what the projector can light from where it sits."
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            adjusting = false
            return
        }
        guard corners != currentCorners else {
            adjusting = false
            return
        }
        moving = true
        let hold = supportsHold
        Task { @MainActor in
            var failed = false
            do {
                let state = try await client.setCorners(corners, hold: hold)
                self.adopt(state)
                self.appliedPlacement = placement
                self.after = nil
                self.note = state.exact == false
                    ? "The projector stopped one or more corners short. That is its own limit on how far a corner may move."
                    : "Adjusted by hand. Tap Check to measure the result."
            } catch {
                failed = true
                self.stepBack()
                self.problem = error.localizedDescription
            }
            self.moving = false
            if !failed, self.placement != placement {
                self.applyPlacement()
            } else {
                self.adjusting = false
            }
        }
    }

    /// Returns to the last placement the projector accepted.
    private func stepBack() {
        placement = appliedPlacement
        if let applied = appliedPlacement {
            tiltDegrees = applied.tiltDegrees
            UserDefaults.standard.set(applied.tiltDegrees, forKey: "tiltDegrees")
        }
    }

    /// Measures the picture as it is now, without changing it first.
    func check() {
        problem = nil
        note = nil
        refineRounds = 2  // Report only. Do not move anything.
        measurement = Measurement()
        showPattern()
        phase = .checking(0)
    }

    private func record(_ result: KeystoneCore.Measurement.Result) {
        pointsUsed = result.observations.count
        spreadMillimetres = Solver.spread(of: result.observations).map { $0 * 1000 }
    }

    private func fail(_ message: String) {
        problem = message
        phase = .ready
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }

    private static func explain(_ error: Error) -> String {
        switch error {
        case MeasureError.noWall:
            return "The phone could not find the wall. Move a little closer, and make sure nothing is between the phone and the pattern."
        case MeasureError.notAWall:
            return "The surface the pattern is on does not look like a wall. This only works on a vertical wall."
        case MeasureError.tooFewCorners:
            return "Not enough of the pattern was seen. Keep all of it in view and try again."
        case SolveError.mirrored:
            return "The picture looks flipped. Check Projector Placement in the projector's settings."
        case SolveError.noRectangle, SolveError.degenerate, SolveError.tooFewPoints:
            return "The measurement did not make sense. Hold the phone steadier and try again."
        default:
            return error.localizedDescription
        }
    }
}
