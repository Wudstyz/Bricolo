import SwiftUI
import SceneKit

struct ViewerView: NSViewRepresentable {
    let model: ModelScene
    func makeNSView(context: Context) -> SCNView {
        let v = SCNView()
        v.scene = model.scene
        v.pointOfView = model.cameraNode
        v.allowsCameraControl = true
        v.antialiasingMode = .multisampling4X
        v.autoenablesDefaultLighting = false
        v.backgroundColor = NSColor(calibratedWhite: 0.13, alpha: 1)
        v.defaultCameraController.interactionMode = .orbitTurntable
        v.defaultCameraController.target = model.center
        return v
    }
    func updateNSView(_ v: SCNView, context: Context) {
        if v.scene !== model.scene { v.scene = model.scene; v.pointOfView = model.cameraNode; v.defaultCameraController.target = model.center }
    }
}
