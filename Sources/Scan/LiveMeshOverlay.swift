import SwiftUI
import ARKit
import SceneKit

/// Camada transparente desenhada por cima do RoomCaptureView durante o scan:
/// - malha do LiDAR em linhas brancas finas sobre o que já foi escaneado;
/// - véu azul sobre o que ainda não foi escaneado.
///
/// O RoomPlan não liga a reconstrução de malha na ARSession dele, então,
/// depois que ele inicia, rodamos de novo a mesma configuração com
/// `sceneReconstruction = .mesh` (mesma sessão, sem reset).
struct LiveMeshOverlay: UIViewRepresentable {
    let arSession: ARSession
    let active: Bool

    func makeUIView(context: Context) -> LiveMeshSCNView {
        let view = LiveMeshSCNView(session: arSession)
        view.isActive = active
        return view
    }

    func updateUIView(_ uiView: LiveMeshSCNView, context: Context) {
        uiView.isActive = active
    }

    static func dismantleUIView(_ uiView: LiveMeshSCNView, coordinator: ()) {
        uiView.isActive = false
        uiView.delegate = nil
    }
}

final class LiveMeshSCNView: SCNView, SCNSceneRendererDelegate {
    private weak var arSession: ARSession?
    private let cameraNode = SCNNode()
    private let meshRoot = SCNNode()
    private let veilNode: SCNNode

    /// Malhas por anchor e quando foram atualizadas pela última vez.
    private var meshNodes: [UUID: SCNNode] = [:]
    private var meshStamps: [UUID: (time: TimeInterval, faces: Int)] = [:]

    private var lastConfigCheck: TimeInterval = 0
    private var meshEnableAttempts = 0

    /// Liga/desliga a camada (fica oculta enquanto o RoomPlan mostra o resultado).
    var isActive = true {
        didSet {
            guard oldValue != isActive else { return }
            scene?.rootNode.isHidden = !isActive
            if isActive { meshEnableAttempts = 0 }
        }
    }

    init(session: ARSession) {
        arSession = session

        // Véu azul: um plano grande e distante preso à câmera. Ele testa a
        // profundidade, então não aparece onde a malha (mais perto) já existe.
        let veil = SCNPlane(width: 200, height: 200)
        let veilMaterial = SCNMaterial()
        veilMaterial.lightingModel = .constant
        veilMaterial.diffuse.contents = UIColor(red: 0.22, green: 0.27, blue: 0.85, alpha: 0.42)
        veilMaterial.readsFromDepthBuffer = true
        veilMaterial.writesToDepthBuffer = false
        veilMaterial.isDoubleSided = true
        veil.materials = [veilMaterial]
        veilNode = SCNNode(geometry: veil)
        veilNode.position = SCNVector3(0, 0, -15)
        veilNode.renderingOrder = 100
        veilNode.isHidden = true

        super.init(frame: .zero, options: nil)

        let scene = SCNScene()
        scene.background.contents = UIColor.clear
        self.scene = scene
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        rendersContinuously = true
        preferredFramesPerSecond = 30
        antialiasingMode = .none

        let camera = SCNCamera()
        camera.zNear = 0.01
        camera.zFar = 30
        cameraNode.camera = camera
        cameraNode.addChildNode(veilNode)
        scene.rootNode.addChildNode(cameraNode)
        scene.rootNode.addChildNode(meshRoot)
        pointOfView = cameraNode

        delegate = self
    }

    required init?(coder: NSCoder) { nil }

    // MARK: - Render loop

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        guard isActive, let session = arSession, let frame = session.currentFrame else { return }

        // Câmera virtual igual à câmera real.
        let size = bounds.size
        if size.width > 0, size.height > 0 {
            let projection = frame.camera.projectionMatrix(
                for: .portrait, viewportSize: size, zNear: 0.01, zFar: 30)
            cameraNode.camera?.projectionTransform = SCNMatrix4(projection)
            cameraNode.simdTransform = frame.camera.transform
        }

        ensureMeshReconstruction(session: session, time: time)
        updateMeshes(frame.anchors.compactMap { $0 as? ARMeshAnchor }, time: time)
    }

    /// Liga a malha do LiDAR na configuração que o RoomPlan acabou de rodar.
    private func ensureMeshReconstruction(session: ARSession, time: TimeInterval) {
        guard time - lastConfigCheck > 1.0 else { return }
        lastConfigCheck = time
        guard meshEnableAttempts < 3,
              ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh),
              let current = session.configuration as? ARWorldTrackingConfiguration,
              !current.sceneReconstruction.contains(.mesh),
              let copy = current.copy() as? ARWorldTrackingConfiguration
        else { return }
        meshEnableAttempts += 1
        copy.sceneReconstruction = .mesh
        DispatchQueue.main.async {
            session.run(copy)
        }
    }

    private func updateMeshes(_ anchors: [ARMeshAnchor], time: TimeInterval) {
        for anchor in anchors {
            let faces = anchor.geometry.faces.count
            if let stamp = meshStamps[anchor.identifier], let node = meshNodes[anchor.identifier] {
                node.simdTransform = anchor.transform
                // Reconstrói no máximo a cada 0,7 s por pedaço.
                if stamp.faces == faces || time - stamp.time < 0.7 { continue }
            }
            guard let geometries = Self.makeGeometries(anchor.geometry) else { continue }
            let node = meshNodes[anchor.identifier] ?? {
                let n = SCNNode()
                meshRoot.addChildNode(n)
                meshNodes[anchor.identifier] = n
                return n
            }()
            node.childNodes.forEach { $0.removeFromParentNode() }
            let occluder = SCNNode(geometry: geometries.occluder)
            occluder.renderingOrder = 0
            let wire = SCNNode(geometry: geometries.wire)
            wire.renderingOrder = 10
            node.addChildNode(occluder)
            node.addChildNode(wire)
            node.simdTransform = anchor.transform
            meshStamps[anchor.identifier] = (time, faces)
        }

        let alive = Set(anchors.map(\.identifier))
        for id in meshNodes.keys where !alive.contains(id) {
            meshNodes[id]?.removeFromParentNode()
            meshNodes[id] = nil
            meshStamps[id] = nil
        }
        // Sem malha ainda (ou LiDAR indisponível): não pinta a tela toda de azul.
        veilNode.isHidden = meshNodes.isEmpty
    }

    // MARK: - Geometria

    private static let occluderMaterial: SCNMaterial = {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.colorBufferWriteMask = []          // invisível: só escreve profundidade
        m.writesToDepthBuffer = true
        m.isDoubleSided = true
        // Empurra 1,5 cm para trás para as linhas não brigarem com a superfície.
        m.shaderModifiers = [.geometry: "_geometry.position.xyz -= _geometry.normal * 0.015;"]
        return m
    }()

    private static let wireMaterial: SCNMaterial = {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.fillMode = .lines
        m.diffuse.contents = UIColor(white: 1, alpha: 0.75)
        m.readsFromDepthBuffer = true
        m.writesToDepthBuffer = false
        m.isDoubleSided = true
        return m
    }()

    private static func makeGeometries(_ mesh: ARMeshGeometry) -> (occluder: SCNGeometry, wire: SCNGeometry)? {
        let vertices = mesh.vertices
        let normals = mesh.normals
        let faces = mesh.faces
        guard vertices.count > 0, faces.count > 0, faces.indexCountPerPrimitive == 3 else { return nil }

        let vertexData = copy(vertices.buffer, offset: vertices.offset,
                              stride: vertices.stride, count: vertices.count, bytesPerItem: 12)
        let normalData = copy(normals.buffer, offset: normals.offset,
                              stride: normals.stride, count: normals.count, bytesPerItem: 12)
        let indexData = Data(bytes: faces.buffer.contents(),
                             count: faces.count * 3 * faces.bytesPerIndex)

        let vertexSource = SCNGeometrySource(
            data: vertexData, semantic: .vertex, vectorCount: vertices.count,
            usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
            dataOffset: 0, dataStride: 12)
        let normalSource = SCNGeometrySource(
            data: normalData, semantic: .normal, vectorCount: normals.count,
            usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
            dataOffset: 0, dataStride: 12)
        let element = SCNGeometryElement(
            data: indexData, primitiveType: .triangles,
            primitiveCount: faces.count, bytesPerIndex: faces.bytesPerIndex)

        let occluder = SCNGeometry(sources: [vertexSource, normalSource], elements: [element])
        occluder.materials = [occluderMaterial]
        let wire = SCNGeometry(sources: [vertexSource, normalSource], elements: [element])
        wire.materials = [wireMaterial]
        return (occluder, wire)
    }

    /// Copia os dados do buffer do ARKit (que é reaproveitado) para um Data compacto.
    private static func copy(_ buffer: MTLBuffer, offset: Int, stride: Int,
                             count: Int, bytesPerItem: Int) -> Data {
        let base = buffer.contents().advanced(by: offset)
        if stride == bytesPerItem {
            return Data(bytes: base, count: count * bytesPerItem)
        }
        var data = Data(count: count * bytesPerItem)
        data.withUnsafeMutableBytes { raw in
            guard let dst = raw.baseAddress else { return }
            for i in 0..<count {
                dst.advanced(by: i * bytesPerItem)
                    .copyMemory(from: base.advanced(by: i * stride), byteCount: bytesPerItem)
            }
        }
        return data
    }
}
