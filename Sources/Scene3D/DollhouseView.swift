import SceneKit
import SwiftUI

/// Visualização 3D interativa: arrastar para girar, pinça para zoom, dois dedos para mover.
struct DollhouseView: UIViewRepresentable {
    let geometry: ScanGeometry
    let rotation: Double
    let edits: PlanEdits
    let showFurniture: Bool
    /// Muda quando o usuário pede para recentralizar a câmera.
    var resetToken = 0
    /// Muda quando as paredes foram editadas.
    var version = 0

    final class Coordinator {
        var edits: PlanEdits?
        var resetToken = 0
        var version = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero)
        view.backgroundColor = .clear
        view.isOpaque = false
        view.antialiasingMode = .multisampling4X
        // Até 120 quadros por segundo nas telas ProMotion (depende também do Info.plist).
        view.preferredFramesPerSecond = 120
        view.autoenablesDefaultLighting = false
        view.allowsCameraControl = true
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.defaultCameraController.inertiaEnabled = true
        load(into: view, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        let coordinator = context.coordinator
        if coordinator.edits != edits || coordinator.resetToken != resetToken || coordinator.version != version {
            load(into: view, coordinator: coordinator)
        }
        view.scene?.rootNode.childNode(withName: DollhouseBuilder.furnitureNodeName, recursively: true)?
            .isHidden = !showFurniture
    }

    private func load(into view: SCNView, coordinator: Coordinator) {
        let result = DollhouseBuilder.build(geometry: geometry, rotation: rotation, edits: edits)
        view.scene = result.scene
        view.pointOfView = result.camera
        view.defaultCameraController.target = result.center
        result.scene.rootNode.childNode(withName: DollhouseBuilder.furnitureNodeName, recursively: true)?
            .isHidden = !showFurniture
        coordinator.edits = edits
        coordinator.resetToken = resetToken
        coordinator.version = version
    }
}

/// Fundo contínuo para o modelo, sem linhas competindo com as paredes.
struct ModelBackdrop: View {
    var body: some View {
        RadialGradient(colors: [Color(red: 0.105, green: 0.17, blue: 0.27), .hsCanvas],
                       center: .center, startRadius: 12, endRadius: 400)
    }
}
