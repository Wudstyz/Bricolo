import SwiftUI
import SceneKit
import BricoloCore

/// Vue 3D avec un bouton « Recentrer » (ou double-clic) pour retrouver le modèle après un glissé qui l'a fait sortir du cadre.
struct ViewerView: View {
    let model: ModelScene
    @State private var token = 0
    var body: some View {
        ZStack(alignment: .topTrailing) {
            SceneRepresentable(model: model, token: token, onDoubleClick: { token += 1 })
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
                .shadow(color: .black.opacity(0.10), radius: 14, y: 6)
            Button { token += 1 } label: {
                Label(L.t("Recentrer", "Re-centre"), systemImage: "scope").font(.caption)
            }
            .buttonStyle(SoftButtonStyle())
            .background(Capsule().fill(.regularMaterial))
            .help(L.t("Remet le modèle au centre de la vue (ou double-clic dans la vue)", "Puts the model back in the centre of the view (or double-click in the view)"))
            .padding(22)
        }.padding(14)
    }
}

private struct SceneRepresentable: NSViewRepresentable {
    let model: ModelScene
    let token: Int
    let onDoubleClick: () -> Void

    final class Coordinator: NSObject {
        var token = 0
        var onDoubleClick: () -> Void = {}
        @objc func doubleClicked() { onDoubleClick() }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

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
        let dbl = NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleClicked))
        dbl.numberOfClicksRequired = 2
        v.addGestureRecognizer(dbl)
        context.coordinator.token = token
        context.coordinator.onDoubleClick = onDoubleClick
        return v
    }

    func updateNSView(_ v: SCNView, context: Context) {
        context.coordinator.onDoubleClick = onDoubleClick
        if v.scene !== model.scene {
            v.scene = model.scene; v.pointOfView = model.cameraNode; v.defaultCameraController.target = model.center
        }
        if context.coordinator.token != token {
            context.coordinator.token = token
            model.resetCamera()
            v.pointOfView = nil
            v.pointOfView = model.cameraNode
            v.defaultCameraController.target = model.center
        }
    }
}
