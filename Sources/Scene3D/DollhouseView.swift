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

/// Fundo do 3D: azul profundo no centro, grade sutil.
struct GridBackdrop: View {
    var body: some View {
        ZStack {
            Color.black
            RadialGradient(colors: [Color(red: 0.04, green: 0.08, blue: 0.26), .black],
                           center: .center, startRadius: 10, endRadius: 420)
            Canvas { context, size in
                var path = Path()
                let step: CGFloat = 30
                var x: CGFloat = 0
                while x <= size.width { path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height)); x += step }
                var y: CGFloat = 0
                while y <= size.height { path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y)); y += step }
                context.stroke(path, with: .color(Color(red: 0.3, green: 0.4, blue: 0.9).opacity(0.08)), lineWidth: 0.6)
            }
        }
    }
}
