import ARKit
import SceneKit
import SwiftUI

/// The live camera picture, drawn by ARKit's own view so it follows the phone's rotation.
struct CameraView: UIViewRepresentable {
    let session: ARSession

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView()
        view.session = session
        view.automaticallyUpdatesLighting = false
        view.rendersContinuously = false
        return view
    }

    func updateUIView(_ view: ARSCNView, context: Context) {}
}
