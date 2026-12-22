import ARKit
import SceneKit
import RoomPlan

/// Liga a malha do ARKit e o cômodo do RoomPlan ao desenho sobre a câmera.
/// A malha é montada em segundo plano, para não travar a imagem da câmera.
/// A cena só é alterada na thread de desenho do SceneKit; o que circula entre
/// threads passa pelo `lock`.
final class CoverageRenderer: NSObject, ARSCNViewDelegate {
    private let overlay = ScanOverlayScene()

    private let lock = NSLock()
    private var active = false
    private var veilAllowed = true
    private var pendingEdges: [OverlayEdge]?
    private var surfaces = Set<UUID>()
    private var alive = Set<UUID>()
    private var queue = LatestQueue<UUID, ARMeshAnchor>()
    private var building = false
    private var ready: [UUID: SCNNode?] = [:]

    private let buildQueue = DispatchQueue(label: "HomeScan3D.malha", qos: .userInitiated)
    /// Última malha montada de cada pedaço. Usado só na `buildQueue`.
    private var built: [UUID: MeshData] = [:]

    // Usados só na thread de desenho.
    private var parents: [UUID: SCNNode] = [:]
    private var meshNodes: [UUID: SCNNode] = [:]

    private struct MeshData: Equatable {
        let vertices: Data
        let vertexCount: Int
        let vertexStride: Int
        let indices: Data
        let faceCount: Int
        let bytesPerIndex: Int
    }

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

        let (active, showVeil, edges, meshes) = lock.withLock { () -> (Bool, Bool, [OverlayEdge]?, [UUID: SCNNode?]) in
            defer { pendingEdges = nil; ready = [:] }
            return (self.active, self.active && veilAllowed, pendingEdges, ready)
        }
        if let edges { overlay.setEdges(edges) }
        overlay.veil.isHidden = !showVeil
        overlay.edgeRoot.isHidden = !active

        for (id, mesh) in meshes {
            meshNodes.removeValue(forKey: id)?.removeFromParentNode()
            guard let mesh, let parent = parents[id] else { continue }
            parent.addChildNode(mesh)
            meshNodes[id] = mesh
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
        let id = anchor.identifier
        parents[id] = nil
        meshNodes.removeValue(forKey: id)?.removeFromParentNode()
        lock.withLock {
            alive.remove(id)
            surfaces.remove(id)
            queue.remove(id)
            ready.removeValue(forKey: id)
        }
        buildQueue.async { [weak self] in self?.built[id] = nil }
    }

    private func enqueue(_ node: SCNNode, _ anchor: ARAnchor) {
        guard let mesh = anchor as? ARMeshAnchor else { return }
        let id = mesh.identifier
        parents[id] = node
        let start = lock.withLock { () -> Bool in
            alive.insert(id)
            queue.push(id, mesh, isNew: !surfaces.contains(id))
            defer { building = true }
            return !building
        }
        if start { buildQueue.async { [weak self] in self?.buildPending() } }
    }

    // MARK: - Segundo plano

    private func buildPending() {
        while let (id, anchor) = nextAnchor() {
            autoreleasepool {
                let data = copyMesh(anchor.geometry)
                // O ARKit também avisa quando nada mudou no pedaço.
                if let data, data == built[id] { return }
                built[id] = data
                let node = data.map {
                    overlay.makeMeshNode(vertices: $0.vertices, vertexCount: $0.vertexCount,
                                         vertexStride: $0.vertexStride, indices: $0.indices,
                                         faceCount: $0.faceCount, bytesPerIndex: $0.bytesPerIndex)
                }
                lock.withLock {
                    guard alive.contains(id) else { return }
                    ready.updateValue(node, forKey: id)
                    if node != nil { surfaces.insert(id) } else { surfaces.remove(id) }
                }
            }
        }
    }

    private func nextAnchor() -> (id: UUID, item: ARMeshAnchor)? {
        lock.withLock {
            let next = queue.pop()
            if next == nil { building = false }
            return next
        }
    }

    /// Copia os buffers, porque o ARKit pode reaproveitá-los.
    private func copyMesh(_ mesh: ARMeshGeometry) -> MeshData? {
        let vertices = mesh.vertices
        let faces = mesh.faces
        guard vertices.count > 0, vertices.format == .float3,
              faces.count > 0, faces.indexCountPerPrimitive == 3 else { return nil }
        let byteCount = (vertices.count - 1) * vertices.stride + 3 * MemoryLayout<Float>.size
        let indexCount = faces.count * 3 * faces.bytesPerIndex
        guard vertices.offset + byteCount <= vertices.buffer.length,
              indexCount <= faces.buffer.length else { return nil }
        return MeshData(
            vertices: Data(bytes: vertices.buffer.contents().advanced(by: vertices.offset), count: byteCount),
            vertexCount: vertices.count, vertexStride: vertices.stride,
            indices: Data(bytes: faces.buffer.contents(), count: indexCount),
            faceCount: faces.count, bytesPerIndex: faces.bytesPerIndex)
    }
}
