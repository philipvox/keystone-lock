import KeystoneCore
import SwiftUI

struct ContentView: View {
    @StateObject private var calibrator = Calibrator()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                // The camera keeps a fixed share of the screen so it never
                // collapses when the panel below has a lot to show.
                CameraView(session: calibrator.session)
                    .frame(height: max(200, geometry.size.height * 0.42))
                    .clipped()
                    .overlay(alignment: .top) { cameraBadge }
                ScrollView { panel }
            }
        }
        .background(Color(.systemBackground))
        .onAppear { calibrator.start() }
        .onChange(of: scenePhase) { phase in
            if phase == .active { calibrator.start() } else { calibrator.pause() }
        }
    }

    /// A short line over the camera picture saying how much of the pattern is in view.
    private var cameraBadge: some View {
        Text(calibrator.markersInView == 0
             ? "No pattern in view"
             : "\(calibrator.markersInView) of 5 pattern codes in view")
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            .padding(.top, 12)
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let progress {
                ProgressView(value: progress)
            }
            if calibrator.phase == .applying {
                if let moved = calibrator.moveProgress {
                    ProgressView(value: moved)
                } else {
                    ProgressView()
                }
            }
            results
            angles
            if calibrator.phase == .done, calibrator.canAdjust {
                adjustments
            }
            if let note = calibrator.note {
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
            if let problem = calibrator.problem {
                Text(problem).font(.footnote).foregroundStyle(.red)
            }
            buttons
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var title: String {
        switch calibrator.phase {
        case .searching: return "Point the camera at the pattern"
        case .ready: return "Ready to measure"
        case .measuring: return "Measuring the wall"
        case .solved: return "Here is the correction"
        case .applying: return "Moving the corners"
        case .checking: return "Checking the result"
        case .done: return "Done"
        }
    }

    private var detail: String {
        switch calibrator.phase {
        case .searching:
            if !calibrator.hasLiDAR {
                return "This iPhone has no LiDAR sensor, so the wall is found from camera motion alone. That is less exact, most of all on a dark wall."
            }
            return "Open Keystone Lock on the projector, then stand where you can see the whole picture."
        case .ready:
            let name = calibrator.projectorName ?? "the projector"
            return "Connected to \(name). Keep the whole pattern in view and hold the phone fairly still."
        case .measuring:
            return calibrator.trackingIsGood
                ? "Keep the whole pattern in view. A little hand movement helps."
                : "The phone has lost track of the room. Move it slowly until it recovers."
        case .solved:
            return "Nothing has changed yet. Applying takes a few seconds, and the pattern is hidden while the corners move."
        case .applying:
            return "The projector is stepping each corner to its new place."
        case .checking:
            return "Keep the pattern in view once more so the result can be measured."
        case .done:
            return "The corners are saved on the projector. Use the controls below to line the picture up with your screen. It stays 16:9 whatever you do. The pattern is hidden while you adjust and comes back a few seconds after."
        }
    }

    private var progress: Double? {
        switch calibrator.phase {
        case .measuring(let value), .checking(let value): return value
        default: return nil
        }
    }

    @ViewBuilder
    private var results: some View {
        if calibrator.before != nil || calibrator.after != nil {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    Text("")
                    Text("Tilt").font(.caption).foregroundStyle(.secondary)
                    Text("Corners").font(.caption).foregroundStyle(.secondary)
                    Text("Shape").font(.caption).foregroundStyle(.secondary)
                }
                if let before = calibrator.before {
                    row("Now", before)
                }
                if let predicted = calibrator.predicted, calibrator.after == nil {
                    row("After", predicted)
                }
                if let after = calibrator.after {
                    row("Measured", after)
                }
            }
            .font(.subheadline.monospacedDigit())

            if let points = calibrator.pointsUsed, let spread = calibrator.spreadMillimetres {
                Text(String(format: "Measured from %d points that agree within %.1f mm.", points, spread))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let inches = calibrator.diagonalInches, let distance = calibrator.wallDistance {
                Text(String(format: "Picture: %.0f inches across the diagonal. Phone to wall: %.1f m.", inches, distance))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// The angles behind the numbers: the tilt in use, the wall's lean, and
    /// what the projector does to the picture before any correction.
    @ViewBuilder
    private var angles: some View {
        if let report = calibrator.throwReport {
            VStack(alignment: .leading, spacing: 4) {
                Text(tiltDescription)
                if let lean = calibrator.wallLean {
                    Text(String(format: "The wall leans %.1f° from vertical.", lean))
                }
                Text(String(format: "Uncorrected, the projector's picture is %@, %@ and turned %@.",
                            sided(report.rightVersusLeftPercent, "taller on the right", "taller on the left"),
                            sided(report.topVersusBottomPercent, "wider at the top", "wider at the bottom"),
                            turned(report.tiltDegrees)))
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var tiltDescription: String {
        abs(calibrator.tiltDegrees) < 0.05
            ? "The picture is set level to gravity."
            : "The picture is set \(turned(calibrator.tiltDegrees)) from level, to match your screen."
    }

    private func sided(_ percent: Double, _ positive: String, _ negative: String) -> String {
        String(format: "%.1f%% %@", abs(percent), percent >= 0 ? positive : negative)
    }

    private func turned(_ degrees: Double) -> String {
        String(format: "%.1f° %@", abs(degrees), degrees >= 0 ? "clockwise" : "anticlockwise")
    }

    /// Hand controls. Every change keeps the picture a 16:9 rectangle.
    private var adjustments: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                Text("Tilt").foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    nudgeButton("rotate.left", "Turn anticlockwise", .anticlockwise)
                    nudgeButton("rotate.right", "Turn clockwise", .clockwise)
                    Button("Level") { calibrator.nudge(.levelToGravity) }
                        .buttonStyle(.bordered)
                        .disabled(abs(calibrator.tiltDegrees) < 0.05)
                    Text(String(format: "%+.1f°", calibrator.tiltDegrees))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    if calibrator.adjusting {
                        ProgressView().padding(.leading, 4)
                    }
                }
            }
            GridRow {
                Text("Size").foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    nudgeButton("minus", "Smaller", .smaller)
                    nudgeButton("plus", "Bigger", .bigger)
                }
            }
            GridRow {
                Text("Move").foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    nudgeButton("arrow.left", "Move left", .left)
                    nudgeButton("arrow.up", "Move up", .up)
                    nudgeButton("arrow.down", "Move down", .down)
                    nudgeButton("arrow.right", "Move right", .right)
                }
            }
        }
        .font(.subheadline)
    }

    private func nudgeButton(_ symbol: String, _ label: String, _ nudge: Calibrator.Nudge) -> some View {
        Button { calibrator.nudge(nudge) } label: {
            Image(systemName: symbol).frame(width: 28, height: 22)
        }
        .buttonStyle(.bordered)
        .modifier(RepeatWhileHeld())
        .accessibilityLabel(label)
    }

    private func row(_ label: String, _ quality: Quality) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(String(format: "%.2f°", quality.levelDegrees))
            Text(String(format: "%.2f°", quality.squarenessDegrees))
            Text(String(format: "%+.2f%%", quality.aspectErrorPercent))
        }
    }

    @ViewBuilder
    private var buttons: some View {
        HStack(spacing: 12) {
            switch calibrator.phase {
            case .searching, .applying, .measuring, .checking:
                EmptyView()
            case .ready:
                Button("Measure") { calibrator.measure() }
                    .buttonStyle(.borderedProminent)
                    .disabled(calibrator.markersInView < 4 || !calibrator.trackingIsGood)
            case .solved:
                Button("Apply") { calibrator.apply() }
                    .buttonStyle(.borderedProminent)
                Button("Measure again") { calibrator.measure() }
                    .buttonStyle(.bordered)
            case .done:
                Button("Check") { calibrator.check() }
                    .buttonStyle(.borderedProminent)
                    .disabled(calibrator.adjusting)
                Button("Measure again") { calibrator.measure() }
                    .buttonStyle(.bordered)
                    .disabled(calibrator.adjusting)
            }
            if calibrator.canRestore, calibrator.phase == .ready || calibrator.phase == .done || calibrator.phase == .solved {
                Button("Undo all") { calibrator.restore() }
                    .buttonStyle(.bordered)
                    .disabled(calibrator.adjusting)
            }
        }
        .controlSize(.large)
    }
}

/// Keeps a hand control stepping while it is held down, where iOS supports it.
private struct RepeatWhileHeld: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.buttonRepeatBehavior(.enabled)
        } else {
            content
        }
    }
}
