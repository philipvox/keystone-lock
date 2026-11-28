import Foundation
import KeystoneCore

/// What the projector app reports about itself.
struct ProjectorState: Decodable {
    struct MarkerDTO: Decodable {
        let id: Int
        let corners: [[Double]]
    }

    let app: String
    let api: Int
    let model: String
    let firmware: String
    let status: String
    let message: String
    let framebuffer: [Double]?
    let panel: [Double]
    let step: [Double]
    let corners: [[Double]]?
    let restore: [[Double]]?
    let markers: [MarkerDTO]?
    /// Centres of the pattern's dots, in framebuffer pixels. Absent on older projector apps.
    let dots: [[Double]]?
    let dotRadius: Double?
    /// Only on replies to a move: whether every corner reached what was asked.
    let exact: Bool?
    /// Whole percent of a move in flight, or -1 when nothing is moving.
    let progress: Int?

    var cornerQuad: Quad? { corners.flatMap(Self.quad) }
    var restoreQuad: Quad? { restore.flatMap(Self.quad) }

    var patternMarkers: [Marker] {
        (markers ?? []).map { m in
            Marker(id: m.id, corners: m.corners.map { Point2($0[0], $0[1]) })
        }
    }

    var patternDots: [Point2] {
        (dots ?? []).filter { $0.count == 2 }.map { Point2($0[0], $0[1]) }
    }

    var spec: PanelSpec? {
        guard let framebuffer, framebuffer.count == 2, panel.count == 2, step.count == 2 else { return nil }
        return PanelSpec(framebufferWidth: framebuffer[0], framebufferHeight: framebuffer[1],
                         panelWidth: panel[0], panelHeight: panel[1], stepX: step[0], stepY: step[1])
    }

    private static func quad(_ values: [[Double]]) -> Quad? {
        guard values.count == 4, values.allSatisfy({ $0.count == 2 }) else { return nil }
        return Quad(corners: values.map { Point2($0[0], $0[1]) })
    }
}

enum ProjectorError: LocalizedError {
    case refused(String)
    case unreachable

    var errorDescription: String? {
        switch self {
        case .refused(let reason): return reason
        case .unreachable:
            return "The projector did not answer. Check that the phone is on the same Wi-Fi, and that Keystone Lock is allowed under Local Network in the iPhone's Settings."
        }
    }
}

/// Talks to the Keystone Lock app on the projector.
struct ProjectorClient: Equatable {
    let host: String
    let token: String

    /// Reads the address and token from the pattern's middle QR code,
    /// which looks like `KL4|192.168.1.20:8765|a1b2c3d4`.
    init?(payload: String) {
        let parts = payload.split(separator: "|").map(String.init)
        guard parts.count == 3, parts[0].hasPrefix("KL"), !parts[1].isEmpty, !parts[2].isEmpty else { return nil }
        host = parts[1]
        token = parts[2]
    }

    func state() async throws -> ProjectorState {
        try await send("GET", "/state", body: nil, timeout: 8)
    }

    /// Moves the corners. Takes several seconds, longer for big changes.
    ///
    /// With `hold`, the projector keeps its keystone screen open for a few
    /// seconds afterwards, which makes a following move much quicker. The
    /// pattern stays hidden until then, or until `release()`.
    func setCorners(_ quad: Quad, hold: Bool = false) async throws -> ProjectorState {
        let corners = quad.corners.map { [Int($0.x.rounded()), Int($0.y.rounded())] }
        let body = try JSONSerialization.data(withJSONObject: ["corners": corners, "hold": hold])
        return try await send("POST", "/corners", body: body, timeout: 300)
    }

    /// Closes the projector's keystone screen if a held move left it open.
    func release() async throws -> ProjectorState {
        try await send("POST", "/release", body: Data(), timeout: 20)
    }

    func restore() async throws -> ProjectorState {
        try await send("POST", "/restore", body: Data(), timeout: 300)
    }

    private func send(_ method: String, _ path: String, body: Data?, timeout: TimeInterval) async throws -> ProjectorState {
        guard let url = URL(string: "http://\(host)\(path)") else { throw ProjectorError.unreachable }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        request.setValue(token, forHTTPHeaderField: "X-Keystone-Token")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw ProjectorError.unreachable
        }
        guard let http = response as? HTTPURLResponse else { throw ProjectorError.unreachable }
        if http.statusCode != 200 {
            let reason = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
            throw ProjectorError.refused(reason ?? "The projector answered with error \(http.statusCode).")
        }
        return try JSONDecoder().decode(ProjectorState.self, from: data)
    }
}
