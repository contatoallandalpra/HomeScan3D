import SceneKit
import UIKit
import simd

/// Monta a "casa de bonecas" 3D a partir da geometria do scan:
/// paredes com vãos de portas e janelas, piso, móveis e iluminação com sombras.
enum DollhouseBuilder {
    struct Result {
        let scene: SCNScene
        let camera: SCNNode
        let center: SCNVector3
    }

    static let furnitureNodeName = "furniture"

    private static let wallThickness: Float = 0.1

    static func build(geometry g: ScanGeometry, rotation: Double, edits: PlanEdits) -> Result {
        let scene = SCNScene()
        scene.background.contents = UIColor.clear

        let house = SCNNode()
        house.name = "house"
        // Mesma orientação da planta 2D (parede mais longa na horizontal).
        house.simdOrientation = simd_quatf(angle: Float(-rotation), axis: SIMD3(0, 1, 0))

        let structure = SCNNode()
        house.addChildNode(structure)

        let floorY = g.walls.map { $0.transform.columns.3.y - $0.dimensions.y / 2 }.min() ?? 0
        addFloors(g, y: floorY, to: structure)
        for wall in g.walls { structure.addChildNode(wallNode(wall, geometry: g)) }
        for niche in g.niches { structure.addChildNode(recessNode(niche, glass: false)) }
        for window in g.windows where window.dimensions.z > 0.005 {
            structure.addChildNode(recessNode(window, glass: true))
        }
        for beam in g.beams { structure.addChildNode(beamNode(beam)) }

        let furniture = SCNNode()
        furniture.name = furnitureNodeName
        house.addChildNode(furniture)
        for (i, object) in g.objects.enumerated() where !edits.removed.contains(i) {
            furniture.addChildNode(objectNode(object, transform: editedTransform(object.transform, id: i,
                                                                                 edits: edits, rotation: rotation)))
        }

        scene.rootNode.addChildNode(house)

        // Enquadramento
        let (mn, mx) = scene.rootNode.boundingBox
        let lo = SIMD3<Float>(Float(mn.x), Float(mn.y), Float(mn.z))
        let hi = SIMD3<Float>(Float(mx.x), Float(mx.y), Float(mx.z))
        let valid = hi.x >= lo.x && hi.y >= lo.y && hi.z >= lo.z
        let center = valid ? (lo + hi) / 2 : SIMD3<Float>(0, 0, 0)
        let radius = valid ? max(simd_length(hi - lo) / 2, 1) : 3

        let camera = SCNCamera()
        camera.fieldOfView = 38
        camera.zNear = 0.05
        camera.zFar = Double(radius * 20 + 50)
        let cameraNode = SCNNode()
        cameraNode.name = "camera"
        cameraNode.camera = camera
        let dir = simd_normalize(SIMD3<Float>(0.35, 1.2, 1.0))
        let fov = Float(camera.fieldOfView) * .pi / 180
        let distance = radius / sin(fov / 2) * 0.95
        cameraNode.simdPosition = center + dir * distance
        cameraNode.simdLook(at: center)
        scene.rootNode.addChildNode(cameraNode)

        addLights(to: scene.rootNode, center: center, radius: radius)

        return Result(scene: scene, camera: cameraNode,
                      center: SCNVector3(center.x, center.y, center.z))
    }

    // MARK: - Partes

    private static func material(_ color: UIColor, doubleSided: Bool = true) -> SCNMaterial {
        let m = SCNMaterial()
        m.diffuse.contents = color
        m.lightingModel = .blinn
        m.isDoubleSided = doubleSided
        return m
    }

    private static let wallMaterial = material(UIColor(red: 0.93, green: 0.93, blue: 0.91, alpha: 1))
    private static let capMaterial = material(UIColor(red: 0.16, green: 0.2, blue: 0.43, alpha: 1))
    private static let floorMaterial = material(UIColor(red: 0.95, green: 0.91, blue: 0.83, alpha: 1))
    private static let glassMaterial: SCNMaterial = {
        let m = material(UIColor(red: 0.56, green: 0.72, blue: 0.97, alpha: 0.75))
        m.transparencyMode = .dualLayer
        return m
    }()
    private static let beamMaterial = material(UIColor(red: 0.86, green: 0.86, blue: 0.84, alpha: 1))
    private static let furnitureMaterial = material(UIColor(red: 0.80, green: 0.82, blue: 0.96, alpha: 1))

    private static func addFloors(_ g: ScanGeometry, y: Float, to parent: SCNNode) {
        var polygons = FloorPlan.floorPolygons(g)
        if polygons.isEmpty {
            // Sem piso detectado: usa o retângulo que envolve as paredes.
            let pts = g.walls.flatMap { w -> [SIMD2<Float>] in
                let half = w.dimensions.x / 2
                return [SIMD3<Float>(-half, 0, 0), SIMD3<Float>(half, 0, 0)].map {
                    let p = w.transform * SIMD4<Float>($0, 1)
                    return SIMD2(p.x, p.z)
                }
            }
            if let minX = pts.map(\.x).min(), let maxX = pts.map(\.x).max(),
               let minZ = pts.map(\.y).min(), let maxZ = pts.map(\.y).max() {
                polygons = [[CGPoint(x: CGFloat(minX), y: CGFloat(minZ)), CGPoint(x: CGFloat(maxX), y: CGFloat(minZ)),
                             CGPoint(x: CGFloat(maxX), y: CGFloat(maxZ)), CGPoint(x: CGFloat(minX), y: CGFloat(maxZ))]]
            }
        }
        for polygon in polygons {
            guard let first = polygon.first else { continue }
            let path = UIBezierPath()
            // Desenha em (x, -z) e deita o plano: o y do desenho vira -z, o que devolve o z original.
            path.move(to: CGPoint(x: first.x, y: -first.y))
            for p in polygon.dropFirst() { path.addLine(to: CGPoint(x: p.x, y: -p.y)) }
            path.close()
            let shape = SCNShape(path: path, extrusionDepth: 0.04)
            shape.materials = [floorMaterial]
            let node = SCNNode(geometry: shape)
            node.eulerAngles.x = -.pi / 2
            node.simdPosition.y = y - 0.02
            parent.addChildNode(node)
        }
    }

    private struct Hole {
        var x0: Float, x1: Float, y0: Float, y1: Float
        var glass: Bool
    }

    /// Parede em pedaços: sólida entre os vãos, com bandeira acima das portas
    /// e peitoril abaixo das janelas.
    private static func wallNode(_ wall: ScanElement, geometry g: ScanGeometry) -> SCNNode {
        let node = SCNNode()
        node.simdTransform = wall.transform
        let w = wall.dimensions.x, h = wall.dimensions.y, th = wallThickness
        let inverse = wall.transform.inverse

        var holes: [Hole] = []
        func collect(_ elements: [ScanElement], glass: Bool) {
            for e in elements {
                let c = inverse * e.transform.columns.3
                guard abs(c.z) < 0.35, abs(c.x) < w / 2 + 0.05 else { continue }
                let x0 = max(-w / 2, c.x - e.dimensions.x / 2)
                let x1 = min(w / 2, c.x + e.dimensions.x / 2)
                var y0 = max(-h / 2, c.y - e.dimensions.y / 2)
                let y1 = min(h / 2, c.y + e.dimensions.y / 2)
                if !glass, y0 - (-h / 2) < 0.2 { y0 = -h / 2 }
                guard x1 - x0 > 0.05, y1 - y0 > 0.05 else { continue }
                holes.append(Hole(x0: x0, x1: x1, y0: y0, y1: y1, glass: glass))
            }
        }
        collect(g.doors, glass: false)
        collect(g.openings, glass: false)
        collect(g.niches, glass: false)
        // Janelas recuadas ganham o vidro no fundo do recuo (recessNode).
        collect(g.windows.filter { $0.dimensions.z <= 0.005 }, glass: true)
        collect(g.windows.filter { $0.dimensions.z > 0.005 }, glass: false)
        holes.sort { $0.x0 < $1.x0 }

        func piece(_ x0: Float, _ x1: Float, _ y0: Float, _ y1: Float, _ mat: SCNMaterial, depth: Float = th) {
            guard x1 - x0 > 0.005, y1 - y0 > 0.005 else { return }
            let box = SCNBox(width: CGFloat(x1 - x0), height: CGFloat(y1 - y0), length: CGFloat(depth), chamferRadius: 0)
            box.materials = [mat]
            let n = SCNNode(geometry: box)
            n.simdPosition = SIMD3((x0 + x1) / 2, (y0 + y1) / 2, 0)
            node.addChildNode(n)
        }

        // Estende as pontas meia espessura para fechar os cantos.
        var cursor = -w / 2 - th / 2
        for hole in holes {
            let start = max(hole.x0, cursor)
            guard hole.x1 > start else { continue }
            piece(cursor, start, -h / 2, h / 2, wallMaterial)
            piece(start, hole.x1, -h / 2, hole.y0, wallMaterial)
            piece(start, hole.x1, hole.y1, h / 2, wallMaterial)
            if hole.glass { piece(start, hole.x1, hole.y0, hole.y1, glassMaterial, depth: 0.02) }
            cursor = hole.x1
        }
        piece(cursor, w / 2 + th / 2, -h / 2, h / 2, wallMaterial)

        // Acabamento azul no topo da parede
        let cap = SCNBox(width: CGFloat(w + th), height: 0.03, length: CGFloat(th + 0.01), chamferRadius: 0)
        cap.materials = [capMaterial]
        let capNode = SCNNode(geometry: cap)
        capNode.simdPosition = SIMD3(0, h / 2 + 0.015, 0)
        node.addChildNode(capNode)
        return node
    }

    /// Nicho ou recuo de janela: fundo e laterais atrás do furo na parede.
    /// No sistema local, +z aponta para fora do cômodo e a face interna da parede fica em z = -espessura/2.
    private static func recessNode(_ e: ScanElement, glass: Bool) -> SCNNode {
        let node = SCNNode()
        node.simdTransform = e.transform
        let w = e.dimensions.x, h = e.dimensions.y, d = e.dimensions.z, t: Float = 0.02
        let front = -wallThickness / 2
        func panel(_ sx: Float, _ sy: Float, _ sz: Float, at p: SIMD3<Float>, _ mat: SCNMaterial) {
            let box = SCNBox(width: CGFloat(sx), height: CGFloat(sy), length: CGFloat(sz), chamferRadius: 0)
            box.materials = [mat]
            let n = SCNNode(geometry: box)
            n.simdPosition = p
            node.addChildNode(n)
        }
        let back = front + d
        panel(w, h, t, at: SIMD3(0, 0, back + t / 2), glass ? glassMaterial : wallMaterial)
        panel(t, h, d, at: SIMD3(-w / 2 - t / 2, 0, front + d / 2), wallMaterial)
        panel(t, h, d, at: SIMD3(w / 2 + t / 2, 0, front + d / 2), wallMaterial)
        panel(w + 2 * t, t, d, at: SIMD3(0, -h / 2 - t / 2, front + d / 2), wallMaterial)
        panel(w + 2 * t, t, d, at: SIMD3(0, h / 2 + t / 2, front + d / 2), wallMaterial)
        return node
    }

    /// Viga ou rebaixo de teto: bloco que desce do teto.
    private static func beamNode(_ e: ScanElement) -> SCNNode {
        let box = SCNBox(width: CGFloat(max(e.dimensions.x, 0.02)), height: CGFloat(max(e.dimensions.y, 0.02)),
                         length: CGFloat(max(e.dimensions.z, 0.02)), chamferRadius: 0)
        box.materials = [beamMaterial]
        let node = SCNNode(geometry: box)
        node.simdTransform = e.transform
        return node
    }

    private static func objectNode(_ object: ScanElement, transform: simd_float4x4) -> SCNNode {
        let d = object.dimensions
        let w = max(d.x, 0.02), h = max(d.y, 0.02), l = max(d.z, 0.02)
        let box = SCNBox(width: CGFloat(w), height: CGFloat(h), length: CGFloat(l),
                         chamferRadius: CGFloat(min(0.04, min(w, min(h, l)) * 0.15)))
        box.materials = [furnitureMaterial]
        let node = SCNNode(geometry: box)
        node.simdTransform = transform
        return node
    }

    /// Aplica no 3D o que foi movido/girado na planta.
    private static func editedTransform(_ t: simd_float4x4, id: Int, edits: PlanEdits, rotation: Double) -> simd_float4x4 {
        var result = t
        let quarter = ((edits.turns[id] ?? 0) % 4 + 4) % 4
        if quarter != 0 {
            let yaw = -Float(quarter) * .pi / 2
            result = simd_float4x4(simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))) * t
            result.columns.3 = t.columns.3
        }
        if let o = edits.offsets[id] {
            // Deslocamento da planta (girada) de volta para o mundo.
            let c = cos(-rotation), s = sin(-rotation)
            let x = Double(o.x) * c - Double(o.y) * s
            let z = Double(o.x) * s + Double(o.y) * c
            result.columns.3.x += Float(x)
            result.columns.3.z += Float(z)
        }
        return result
    }

    private static func addLights(to root: SCNNode, center: SIMD3<Float>, radius: Float) {
        let ambient = SCNLight()
        ambient.type = .ambient
        ambient.intensity = 550
        let ambientNode = SCNNode()
        ambientNode.light = ambient
        root.addChildNode(ambientNode)

        let sun = SCNLight()
        sun.type = .directional
        sun.intensity = 850
        sun.castsShadow = true
        sun.shadowRadius = 4
        sun.shadowSampleCount = 8
        sun.shadowColor = UIColor(white: 0, alpha: 0.3)
        sun.orthographicScale = CGFloat(radius * 1.4)
        sun.zFar = CGFloat(radius * 8)
        let sunNode = SCNNode()
        sunNode.light = sun
        sunNode.simdPosition = center + SIMD3(-radius, radius * 2.2, radius * 0.8)
        sunNode.simdLook(at: center)
        root.addChildNode(sunNode)

        let fill = SCNLight()
        fill.type = .directional
        fill.intensity = 300
        let fillNode = SCNNode()
        fillNode.light = fill
        fillNode.simdPosition = center + SIMD3(radius, radius, -radius)
        fillNode.simdLook(at: center)
        root.addChildNode(fillNode)
    }
}
