import ARKit
import SceneKit

/// O fundo do ARSCNView é a imagem real. Os triângulos escrevem apenas
/// profundidade, bloqueando o plano azul onde o LiDAR já encontrou superfície.
final class CoverageRenderer: NSObject, ARSCNViewDelegate {
    private let veil: SCNNode = {
        let plane = SCNPlane(width: 200, height: 200)
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = UIColor(red: 0.08, green: 0.39, blue: 1, alpha: 0.38)
        material.blendMode = .alpha
        material.readsFromDepthBuffer = true
        material.writesToDepthBuffer = false
        material.isDoubleSided = true
        plane.materials = [material]
        let node = SCNNode(geometry: plane)
        node.position = SCNVector3(0, 0, -15)
        node.renderingOrder = 100
        node.isHidden = true
        return node
    }()

    private let depthOnly: SCNMaterial = {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.colorBufferWriteMask = []
        material.readsFromDepthBuffer = true
        material.writesToDepthBuffer = true
        material.isDoubleSided = true
        return material
    }()

    private let lock = NSLock()
    private var enabled = false
    private var surfaces = Set<UUID>()

    func setActive(_ active: Bool) {
        lock.withLock { enabled = active }
    }

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        guard let camera = renderer.pointOfView else { return }
        if veil.parent !== camera { camera.addChildNode(veil) }
        let hasCoverage = lock.withLock { enabled && !surfaces.isEmpty }
        guard hasCoverage, let view = renderer as? ARSCNView,
              let frame = view.session.currentFrame, case .normal = frame.camera.trackingState else {
            veil.isHidden = true
            return
        }
        veil.isHidden = false
    }

    func renderer(_ renderer: SCNSceneRenderer, didAdd node: SCNNode, for anchor: ARAnchor) {
        update(node, for: anchor)
    }

    func renderer(_ renderer: SCNSceneRenderer, didUpdate node: SCNNode, for anchor: ARAnchor) {
        update(node, for: anchor)
    }

    func renderer(_ renderer: SCNSceneRenderer, didRemove node: SCNNode, for anchor: ARAnchor) {
        guard anchor is ARMeshAnchor else { return }
        _ = lock.withLock { surfaces.remove(anchor.identifier) }
    }

    private func update(_ node: SCNNode, for anchor: ARAnchor) {
        guard let mesh = anchor as? ARMeshAnchor else { return }
        let geometry = makeDepthGeometry(mesh.geometry)
        node.geometry = geometry
        lock.withLock {
            if geometry != nil { surfaces.insert(mesh.identifier) }
            else { surfaces.remove(mesh.identifier) }
        }
    }

    // Copia os buffers no evento da âncora. Mesma contagem de faces não
    // garante que os vértices continuem nas mesmas coordenadas.
    private func makeDepthGeometry(_ mesh: ARMeshGeometry) -> SCNGeometry? {
        let vertices = mesh.vertices
        let faces = mesh.faces
        guard vertices.count > 0, vertices.format == .float3,
              faces.count > 0, faces.indexCountPerPrimitive == 3 else { return nil }
        let byteCount = (vertices.count - 1) * vertices.stride + 3 * MemoryLayout<Float>.size
        let indexCount = faces.count * 3 * faces.bytesPerIndex
        guard vertices.offset + byteCount <= vertices.buffer.length,
              indexCount <= faces.buffer.length else { return nil }

        let positions = Data(bytes: vertices.buffer.contents().advanced(by: vertices.offset),
                             count: byteCount)
        let source = SCNGeometrySource(data: positions, semantic: .vertex, vectorCount: vertices.count,
                                       usesFloatComponents: true, componentsPerVector: 3,
                                       bytesPerComponent: 4, dataOffset: 0, dataStride: vertices.stride)
        let indices = Data(bytes: faces.buffer.contents(), count: indexCount)
        let element = SCNGeometryElement(data: indices, primitiveType: .triangles,
                                         primitiveCount: faces.count, bytesPerIndex: faces.bytesPerIndex)
        let geometry = SCNGeometry(sources: [source], elements: [element])
        geometry.materials = [depthOnly]
        return geometry
    }
}
