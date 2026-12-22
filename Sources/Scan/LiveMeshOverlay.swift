import ARKit
import SceneKit
import RoomPlan

/// Liga a malha do ARKit e o cômodo do RoomPlan ao desenho sobre a câmera.
/// Os nós só são alterados na thread de desenho do SceneKit; o que vem de
/// outras threads passa pelo `lock`.
final class CoverageRenderer: NSObject, ARSCNViewDelegate {
    private let overlay = ScanOverlayScene()

    private let lock = NSLock()
    private var active = false
    private var veilAllowed = true
    private var pendingEdges: [OverlayEdge]?
    private var surfaces = Set<UUID>()

    // Usados só na thread de desenho.
    private var meshNodes: [UUID: SCNNode] = [:]
    private var pendingMeshes: [UUID: (node: SCNNode, anchor: ARMeshAnchor)] = [:]
    private let meshesPerFrame = 6

    /// O LiDAR já entregou alguma superfície?
    var hasSurfaces: Bool { lock.withLock { !surfaces.isEmpty } }

    func setActive(_ value: Bool) {
        lock.withLock { active = value }
    }

    /// Sem malha, o véu cobriria a tela para sempre. Nesse caso ele é desligado.
    func setVeilAllowed(_ value: Bool) {
        lock.withLock { veilAllowed = value }
    }

    func clearRoom() {
        lock.withLock { pendingEdges = [] }
    }

    func show(_ room: CapturedRoom) {
        var edges: [OverlayEdge] = []
        // Parede curva não cabe num retângulo; ela fica só com a malha fina.
        for surface in room.walls + room.doors + room.windows + room.openings where surface.curve == nil {
            edges += OverlayEdge.rectangle(transform: surface.transform, dimensions: surface.dimensions)
        }
        for object in room.objects {
            edges += OverlayEdge.box(transform: object.transform, dimensions: object.dimensions)
        }
        lock.withLock { pendingEdges = edges }
    }

    // MARK: - Thread de desenho

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        guard let camera = renderer.pointOfView, let root = renderer.scene?.rootNode else { return }
        if overlay.veil.parent !== camera { camera.addChildNode(overlay.veil) }
        if overlay.edgeRoot.parent !== root { root.addChildNode(overlay.edgeRoot) }

        let (active, showVeil, edges) = lock.withLock { () -> (Bool, Bool, [OverlayEdge]?) in
            defer { pendingEdges = nil }
            return (self.active, self.active && veilAllowed, pendingEdges)
        }
        if let edges { overlay.setEdges(edges) }
        overlay.veil.isHidden = !showVeil
        overlay.edgeRoot.isHidden = !active

        for id in Array(pendingMeshes.keys.prefix(meshesPerFrame)) {
            if let item = pendingMeshes.removeValue(forKey: id) { rebuild(item.node, item.anchor) }
        }
        for node in meshNodes.values where node.isHidden == active { node.isHidden = !active }
    }

    func renderer(_ renderer: SCNSceneRenderer, didAdd node: SCNNode, for anchor: ARAnchor) {
        enqueue(node, anchor)
    }

    func renderer(_ renderer: SCNSceneRenderer, didUpdate node: SCNNode, for anchor: ARAnchor) {
        enqueue(node, anchor)
    }

    func renderer(_ renderer: SCNSceneRenderer, didRemove node: SCNNode, for anchor: ARAnchor) {
        guard anchor is ARMeshAnchor else { return }
        pendingMeshes[anchor.identifier] = nil
        meshNodes.removeValue(forKey: anchor.identifier)?.removeFromParentNode()
        _ = lock.withLock { surfaces.remove(anchor.identifier) }
    }

    private func enqueue(_ node: SCNNode, _ anchor: ARAnchor) {
        guard let mesh = anchor as? ARMeshAnchor else { return }
        // Guarda só a versão mais nova de cada pedaço.
        pendingMeshes[mesh.identifier] = (node, mesh)
    }

    private func rebuild(_ node: SCNNode, _ anchor: ARMeshAnchor) {
        let id = anchor.identifier
        let new = makeNode(anchor.geometry)
        meshNodes[id]?.removeFromParentNode()
        meshNodes[id] = new
        if let new { node.addChildNode(new) }
        lock.withLock {
            if new != nil { surfaces.insert(id) } else { surfaces.remove(id) }
        }
    }

    /// Copia os buffers, porque o ARKit pode reaproveitá-los.
    private func makeNode(_ mesh: ARMeshGeometry) -> SCNNode? {
        let vertices = mesh.vertices
        let faces = mesh.faces
        guard vertices.count > 0, vertices.format == .float3,
              faces.count > 0, faces.indexCountPerPrimitive == 3 else { return nil }
        let byteCount = (vertices.count - 1) * vertices.stride + 3 * MemoryLayout<Float>.size
        let indexCount = faces.count * 3 * faces.bytesPerIndex
        guard vertices.offset + byteCount <= vertices.buffer.length,
              indexCount <= faces.buffer.length else { return nil }
        return overlay.makeMeshNode(
            vertices: Data(bytes: vertices.buffer.contents().advanced(by: vertices.offset), count: byteCount),
            vertexCount: vertices.count, vertexStride: vertices.stride,
            indices: Data(bytes: faces.buffer.contents(), count: indexCount),
            faceCount: faces.count, bytesPerIndex: faces.bytesPerIndex)
    }
}
