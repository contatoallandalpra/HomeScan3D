import SceneKit
import simd
#if canImport(UIKit)
import UIKit
private typealias OverlayColor = UIColor
#else
import AppKit
private typealias OverlayColor = NSColor
#endif

/// Um traço grosso, em coordenadas do mundo.
struct OverlayEdge {
    let start: SIMD3<Float>
    let end: SIMD3<Float>

    /// Contorno de um retângulo no plano XY local (parede, porta, janela).
    static func rectangle(transform: simd_float4x4, dimensions: SIMD3<Float>) -> [OverlayEdge] {
        let x = dimensions.x / 2, y = dimensions.y / 2
        let corners = [SIMD3(-x, -y, 0), SIMD3(x, -y, 0), SIMD3(x, y, 0), SIMD3(-x, y, 0)]
            .map { world($0, transform) }
        return (0..<4).map { OverlayEdge(start: corners[$0], end: corners[($0 + 1) % 4]) }
    }

    /// As 12 arestas de uma caixa (móvel).
    static func box(transform: simd_float4x4, dimensions: SIMD3<Float>) -> [OverlayEdge] {
        let half = dimensions / 2
        let corners = (0..<8).map { i -> SIMD3<Float> in
            let sign = SIMD3<Float>(i & 1 == 0 ? -1 : 1, i & 2 == 0 ? -1 : 1, i & 4 == 0 ? -1 : 1)
            return world(half * sign, transform)
        }
        var edges: [OverlayEdge] = []
        for i in 0..<8 {
            for bit in [1, 2, 4] where i & bit == 0 {
                edges.append(OverlayEdge(start: corners[i], end: corners[i | bit]))
            }
        }
        return edges
    }

    private static func world(_ point: SIMD3<Float>, _ transform: simd_float4x4) -> SIMD3<Float> {
        let p = transform * SIMD4(point, 1)
        return SIMD3(p.x, p.y, p.z)
    }
}

/// Peças desenhadas sobre a câmera, sem depender do ARKit:
/// 1. a malha escreve só profundidade, na superfície já lida;
/// 2. a mesma malha aparece em linhas brancas finas;
/// 3. um véu azul distante cobre tudo que não tem malha na frente;
/// 4. traços grossos marcam paredes, portas, janelas e móveis.
final class ScanOverlayScene {
    let veil: SCNNode
    let edgeRoot = SCNNode()

    private let depthOnly: SCNMaterial
    private let wire: SCNMaterial
    private let edgeGeometry: SCNGeometry
    private var edgeNodes: [SCNNode] = []

    init() {
        let blue = SCNMaterial()
        blue.lightingModel = .constant
        blue.diffuse.contents = OverlayColor(red: 0.13, green: 0.25, blue: 0.95, alpha: 0.45)
        blue.blendMode = .alpha
        blue.readsFromDepthBuffer = true
        blue.writesToDepthBuffer = false
        blue.isDoubleSided = true
        let plane = SCNPlane(width: 200, height: 200)
        plane.materials = [blue]
        veil = SCNNode(geometry: plane)
        veil.simdPosition = SIMD3(0, 0, -15)
        veil.renderingOrder = 100
        veil.isHidden = true

        depthOnly = SCNMaterial()
        depthOnly.lightingModel = .constant
        depthOnly.colorBufferWriteMask = []
        depthOnly.readsFromDepthBuffer = true
        depthOnly.writesToDepthBuffer = true
        depthOnly.isDoubleSided = true

        wire = SCNMaterial()
        wire.lightingModel = .constant
        wire.fillMode = .lines
        wire.diffuse.contents = OverlayColor(white: 1, alpha: 0.8)
        wire.blendMode = .alpha
        wire.readsFromDepthBuffer = true
        wire.writesToDepthBuffer = false
        wire.isDoubleSided = true
        // Aproxima as linhas 1% da câmera. A posição na tela não muda, mas
        // elas deixam de disputar profundidade com a própria superfície.
        wire.shaderModifiers = [.geometry: """
        float4 viewPosition = scn_node.modelViewTransform * _geometry.position;
        viewPosition.xyz *= 0.99;
        _geometry.position = scn_node.inverseModelViewTransform * viewPosition;
        """]

        let white = SCNMaterial()
        white.lightingModel = .constant
        white.diffuse.contents = OverlayColor.white
        white.readsFromDepthBuffer = false
        white.writesToDepthBuffer = false
        let box = SCNBox(width: 1, height: 1, length: 1, chamferRadius: 0)
        box.materials = [white]
        edgeGeometry = box
        edgeRoot.isHidden = true
    }

    /// Nó com a superfície invisível e as linhas finas por cima dela.
    func makeMeshNode(vertices: Data, vertexCount: Int, vertexStride: Int,
                      indices: Data, faceCount: Int, bytesPerIndex: Int) -> SCNNode {
        let source = SCNGeometrySource(data: vertices, semantic: .vertex, vectorCount: vertexCount,
                                       usesFloatComponents: true, componentsPerVector: 3,
                                       bytesPerComponent: 4, dataOffset: 0, dataStride: vertexStride)
        let element = SCNGeometryElement(data: indices, primitiveType: .triangles,
                                         primitiveCount: faceCount, bytesPerIndex: bytesPerIndex)
        let surface = SCNGeometry(sources: [source], elements: [element])
        surface.materials = [depthOnly]
        let surfaceNode = SCNNode(geometry: surface)
        surfaceNode.renderingOrder = -10

        let lines = SCNGeometry(sources: [source], elements: [element])
        lines.materials = [wire]
        let linesNode = SCNNode(geometry: lines)
        linesNode.renderingOrder = 50

        let node = SCNNode()
        node.addChildNode(surfaceNode)
        node.addChildNode(linesNode)
        return node
    }

    /// Reaproveita os nós, porque o RoomPlan atualiza o cômodo várias vezes por segundo.
    func setEdges(_ edges: [OverlayEdge], thickness: Float = 0.016) {
        while edgeNodes.count < edges.count {
            let node = SCNNode(geometry: edgeGeometry)
            node.renderingOrder = 200
            edgeRoot.addChildNode(node)
            edgeNodes.append(node)
        }
        for (i, node) in edgeNodes.enumerated() {
            guard i < edges.count else { node.isHidden = true; continue }
            var direction = edges[i].end - edges[i].start
            let length = simd_length(direction)
            guard length > 0.001 else { node.isHidden = true; continue }
            direction /= length
            // O traço é simétrico: evita a rotação indefinida de 180 graus.
            if direction.y < 0 { direction = -direction }
            node.simdPosition = (edges[i].start + edges[i].end) / 2
            node.simdOrientation = simd_quatf(from: SIMD3(0, 1, 0), to: direction)
            node.simdScale = SIMD3(thickness, length + thickness, thickness)
            node.isHidden = false
        }
    }
}
