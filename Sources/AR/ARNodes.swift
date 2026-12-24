import SceneKit
import UIKit
import simd

/// Peças desenhadas sobre a câmera: linhas, etiquetas de medida e móveis translúcidos.
@MainActor
enum ARNodes {
    static let labelName = "medida"
    static let handleName = "alca"
    static let white = flat(.white)
    static let orange = flat(UIColor(red: 1, green: 0.62, blue: 0.2, alpha: 1))
    static let blue = flat(UIColor(red: 0.40, green: 0.70, blue: 1.00, alpha: 1))
    private static let fill = flat(UIColor(red: 0.66, green: 0.66, blue: 0.96, alpha: 0.38), depth: false)
    private static let areaFill = flat(UIColor(red: 0.25, green: 0.18, blue: 0.35, alpha: 0.35), depth: false)
    /// Não aparece, mas recebe o toque: facilita pegar cadeiras e mesas pelos vãos.
    private static let touch: SCNMaterial = {
        let m = flat(.white, depth: false)
        m.colorBufferWriteMask = []
        return m
    }()

    private static let handleRing = overlay(.white)
    private static let handleCore = overlay(UIColor(red: 1, green: 0.55, blue: 0.1, alpha: 1))

    /// Sempre visível, mesmo atrás do móvel.
    private static func overlay(_ color: UIColor) -> SCNMaterial {
        let m = flat(color, depth: false)
        m.readsFromDepthBuffer = false
        return m
    }

    private static func flat(_ color: UIColor, depth: Bool = true) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = color
        m.isDoubleSided = true
        m.writesToDepthBuffer = depth
        return m
    }

    // MARK: Linhas e etiquetas

    /// Cubo e esfera de lado 1, reaproveitados por todas as linhas e pontos de um material.
    /// Criar geometria nova a cada quadro era o que mais causava engasgos.
    private static var cubes: [ObjectIdentifier: SCNGeometry] = [:]
    private static var spheres: [ObjectIdentifier: SCNGeometry] = [:]

    private static func cube(_ material: SCNMaterial) -> SCNGeometry {
        if let cached = cubes[ObjectIdentifier(material)] { return cached }
        let box = SCNBox(width: 1, height: 1, length: 1, chamferRadius: 0)
        box.materials = [material]
        cubes[ObjectIdentifier(material)] = box
        return box
    }

    private static func sphere(_ material: SCNMaterial) -> SCNGeometry {
        if let cached = spheres[ObjectIdentifier(material)] { return cached }
        let sphere = SCNSphere(radius: 1)
        sphere.segmentCount = 12
        sphere.materials = [material]
        spheres[ObjectIdentifier(material)] = sphere
        return sphere
    }

    static func line(_ a: SIMD3<Float>, _ b: SIMD3<Float>, width: Float = 0.006, _ material: SCNMaterial) -> SCNNode {
        let node = SCNNode()
        let length = simd_distance(a, b)
        guard length > 0.001 else { return node }
        node.geometry = cube(material)
        node.simdPosition = (a + b) / 2
        // Uma linha é igual nos dois sentidos; inverter evita o giro indefinido de 180°.
        var direction = (b - a) / length
        if direction.z < 0 { direction = -direction }
        node.simdOrientation = simd_quatf(from: SIMD3(0, 0, 1), to: direction)
        node.simdScale = SIMD3(width, width, length)
        return node
    }

    static func dot(_ p: SIMD3<Float>, radius: Float = 0.012, _ material: SCNMaterial) -> SCNNode {
        let node = SCNNode(geometry: sphere(material))
        node.simdPosition = p
        node.simdScale = SIMD3(repeating: radius)
        return node
    }

    private static let labels = NSCache<NSString, SCNPlane>()

    /// Etiqueta branca sempre virada para a câmera. O tamanho é ajustado a cada quadro pela distância.
    static func label(_ text: String, at p: SIMD3<Float>) -> SCNNode {
        let plane = labels.object(forKey: text as NSString) ?? makeLabel(text)
        let node = SCNNode(geometry: plane)
        node.name = labelName
        node.renderingOrder = 100
        node.simdPosition = p
        node.simdScale = SIMD3(repeating: 0.04)
        node.constraints = [SCNBillboardConstraint()]
        return node
    }

    private static func makeLabel(_ text: String) -> SCNPlane {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 48, weight: .semibold),
            .foregroundColor: UIColor.black,
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let textSize = string.size()
        let size = CGSize(width: ceil(textSize.width) + 48, height: 72)
        // Escala 1: na escala da tela a imagem teria nove vezes mais pixels, sem ganho visível.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIColor.white.setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 36).fill()
            string.draw(at: CGPoint(x: 24, y: (size.height - textSize.height) / 2))
        }
        // Altura 1; a escala por quadro define o tamanho real.
        let plane = SCNPlane(width: size.width / size.height, height: 1)
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = image
        material.isDoubleSided = true
        material.readsFromDepthBuffer = false
        material.writesToDepthBuffer = false
        plane.materials = [material]
        labels.setObject(plane, forKey: text as NSString)
        return plane
    }

    /// Linha com a medida no meio.
    static func dimension(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ material: SCNMaterial, text: String? = nil) -> SCNNode {
        let node = SCNNode()
        node.addChildNode(line(a, b, material))
        node.addChildNode(dot(a, radius: 0.008, material))
        node.addChildNode(dot(b, radius: 0.008, material))
        node.addChildNode(label(text ?? PlanFormat.meters(Double(simd_distance(a, b))), at: (a + b) / 2))
        return node
    }

    // MARK: Móveis

    /// Bloco de um móvel, em frações da largura, altura e profundidade (0…1).
    /// Em z, 0 é o fundo (encosto, cabeceira), como nos símbolos da planta 2D.
    private struct Part {
        var x: ClosedRange<Float> = 0...1
        var y: ClosedRange<Float> = 0...1
        var z: ClosedRange<Float> = 0...1
    }

    private static func parts(_ item: DrawnPlan.Item) -> [Part] {
        let w = Float(max(item.width, 0.02)), h = Float(max(item.height, 0.01)), d = Float(max(item.depth, 0.02))
        /// Espessura em metros convertida para fração, sem passar de um terço da peça.
        func f(_ meters: Float, of size: Float) -> Float { min(meters / size, 0.33) }
        switch item.category {
        case "bed":
            let pillow = min(0.38 / d, 0.3)
            var result = [Part(y: 0...0.75, z: f(0.06, of: d)...1), Part(z: 0...f(0.06, of: d))]
            if w > 1.2 {
                result.append(Part(x: 0.06...0.46, y: 0.75...0.95, z: f(0.1, of: d)...(f(0.1, of: d) + pillow)))
                result.append(Part(x: 0.54...0.94, y: 0.75...0.95, z: f(0.1, of: d)...(f(0.1, of: d) + pillow)))
            } else {
                result.append(Part(x: 0.12...0.88, y: 0.75...0.95, z: f(0.1, of: d)...(f(0.1, of: d) + pillow)))
            }
            return result
        case "sofa":
            let arm = f(0.18, of: w), back = f(0.25, of: d)
            let seats = max(1, min(4, Int((w / 0.75).rounded())))
            var result = [Part(z: 0...back), Part(x: 0...arm, y: 0...0.7, z: back...1),
                          Part(x: (1 - arm)...1, y: 0...0.7, z: back...1)]
            let seat = (1 - 2 * arm) / Float(seats)
            for i in 0..<seats {
                let start = arm + seat * Float(i)
                result.append(Part(x: start...(start + seat), y: 0...0.52, z: back...1))
            }
            return result
        case "chair":
            let lx = f(0.04, of: w), lz = f(0.04, of: d)
            return [Part(y: 0.46...0.52), Part(y: 0.52...1, z: 0...lz)] + legs(lx, lz, top: 0.46)
        case "table":
            let top = 1 - f(0.04, of: h)
            return [Part(y: top...1)] + legs(f(0.05, of: w), f(0.05, of: d), top: top)
        case "storage":
            let doors = max(1, min(6, Int((w / 0.5).rounded())))
            return (0..<doors).map { Part(x: (Float($0) / Float(doors))...(Float($0 + 1) / Float(doors))) }
        case "refrigerator":
            return [Part(y: 0...0.65), Part(y: 0.65...1)]
        case "toilet":
            return [Part(z: 0...0.3), Part(x: 0.08...0.92, y: 0...0.55, z: 0.3...1)]
        case "stairs":
            let steps = max(3, min(20, Int((h / 0.18).rounded())))
            return (0..<steps).map {
                let i = Float($0), n = Float(steps)
                return Part(y: 0...((i + 1) / n), z: (1 - (i + 1) / n)...(1 - i / n))
            }
        default:
            return [Part()]
        }
    }

    private static func legs(_ x: Float, _ z: Float, top: Float) -> [Part] {
        [Part(x: 0...x, y: 0...top, z: 0...z), Part(x: (1 - x)...1, y: 0...top, z: 0...z),
         Part(x: 0...x, y: 0...top, z: (1 - z)...1), Part(x: (1 - x)...1, y: 0...top, z: (1 - z)...1)]
    }

    /// Móvel com a origem no centro da base, nas coordenadas da planta.
    static func furniture(_ item: DrawnPlan.Item, name: String, selected: Bool, dimensions: Bool) -> SCNNode {
        let node = SCNNode()
        node.name = name
        node.simdPosition = SIMD3(Float(item.center.x), Float(item.base), Float(item.center.y))
        node.simdOrientation = simd_quatf(angle: Float(-item.angle), axis: SIMD3(0, 1, 0))
        let size = SIMD3<Float>(Float(max(item.width, 0.02)), Float(max(item.height, 0.01)), Float(max(item.depth, 0.02)))
        let flatArea = item.height < 0.03
        let edge = selected ? orange : white
        var body = Mesh(), edges = Mesh()
        for part in parts(item) {
            let lo = SIMD3((part.x.lowerBound - 0.5) * size.x, part.y.lowerBound * size.y, (part.z.lowerBound - 0.5) * size.z)
            let hi = SIMD3((part.x.upperBound - 0.5) * size.x, part.y.upperBound * size.y, (part.z.upperBound - 0.5) * size.z)
            body.add(lo, hi)
            addEdges(lo, hi, flat: flatArea, to: &edges)
        }
        node.addChildNode(body.node(flatArea ? areaFill : fill))
        node.addChildNode(edges.node(edge))
        let hit = SCNBox(width: CGFloat(size.x), height: CGFloat(max(size.y, 0.03)), length: CGFloat(size.z), chamferRadius: 0)
        hit.materials = [touch]
        let hitNode = SCNNode(geometry: hit)
        hitNode.simdPosition.y = size.y / 2
        node.addChildNode(hitNode)

        if selected {
            for handle in ResizeHandle.allCases { node.addChildNode(handleNode(at: handle.local(size))) }
        }
        if selected || dimensions {
            let x = size.x / 2, z = size.z / 2, gap: Float = 0.05
            node.addChildNode(dimension(SIMD3(-x, 0.005, z + gap), SIMD3(x, 0.005, z + gap), edge))
            node.addChildNode(dimension(SIMD3(x + gap, 0.005, -z), SIMD3(x + gap, 0.005, z), edge))
            if !flatArea { node.addChildNode(dimension(SIMD3(-x - gap, 0, z + gap), SIMD3(-x - gap, size.y, z + gap), edge)) }
        }
        return node
    }

    /// Junta muitos blocos numa malha só: um móvel vira um único desenho, mesmo com dezenas de arestas.
    private struct Mesh {
        private var vertices: [SCNVector3] = []
        private var faces: [Int32] = []

        mutating func add(_ lo: SIMD3<Float>, _ hi: SIMD3<Float>) {
            let first = Int32(vertices.count)
            for i in 0..<8 {
                vertices.append(SCNVector3(i & 1 == 0 ? lo.x : hi.x, i & 2 == 0 ? lo.y : hi.y, i & 4 == 0 ? lo.z : hi.z))
            }
            let quads: [[Int32]] = [[0, 1, 3, 2], [4, 5, 7, 6], [0, 1, 5, 4], [2, 3, 7, 6], [0, 2, 6, 4], [1, 3, 7, 5]]
            for q in quads { faces += [q[0], q[1], q[2], q[0], q[2], q[3]].map { first + $0 } }
        }

        func node(_ material: SCNMaterial) -> SCNNode {
            let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices)],
                                       elements: [SCNGeometryElement(indices: faces, primitiveType: .triangles)])
            geometry.materials = [material]
            return SCNNode(geometry: geometry)
        }
    }

    /// Bolinha de puxar. O tamanho na tela é mantido a cada quadro, como nas etiquetas.
    private static func handleNode(at p: SIMD3<Float>) -> SCNNode {
        let node = SCNNode()
        node.name = handleName
        node.simdPosition = p
        node.simdScale = SIMD3(repeating: 0.02)
        let ring = dot(.zero, radius: 1, handleRing), core = dot(.zero, radius: 0.68, handleCore)
        ring.renderingOrder = 90
        core.renderingOrder = 91
        node.addChildNode(ring)
        node.addChildNode(core)
        return node
    }

    /// Caixa em marcação, refeita enquanto a mira anda: só peças reaproveitadas, sem criar malha.
    /// `texts`: largura, profundidade e altura.
    static func preview(_ item: DrawnPlan.Item, texts: [String]) -> SCNNode {
        let node = SCNNode()
        node.simdPosition = SIMD3(Float(item.center.x), Float(item.base), Float(item.center.y))
        node.simdOrientation = simd_quatf(angle: Float(-item.angle), axis: SIMD3(0, 1, 0))
        let x = Float(item.width) / 2, z = Float(item.depth) / 2, h = Float(item.height), gap: Float = 0.05
        let flatArea = item.height < 0.03
        let body = SCNNode(geometry: cube(flatArea ? areaFill : fill))
        body.simdPosition.y = h / 2
        body.simdScale = SIMD3(2 * x, max(h, 0.002), 2 * z)
        node.addChildNode(body)
        let base = [SIMD2(-x, -z), SIMD2(x, -z), SIMD2(x, z), SIMD2(-x, z)]
        for i in 0..<4 {
            let a = base[i], b = base[(i + 1) % 4]
            node.addChildNode(line(SIMD3(a.x, h, a.y), SIMD3(b.x, h, b.y), orange))
            if flatArea { continue }
            node.addChildNode(line(SIMD3(a.x, 0, a.y), SIMD3(b.x, 0, b.y), orange))
            node.addChildNode(line(SIMD3(a.x, 0, a.y), SIMD3(a.x, h, a.y), orange))
        }
        node.addChildNode(dimension(SIMD3(-x, 0.005, z + gap), SIMD3(x, 0.005, z + gap), orange, text: texts[0]))
        node.addChildNode(dimension(SIMD3(x + gap, 0.005, -z), SIMD3(x + gap, 0.005, z), orange, text: texts[1]))
        if !flatArea {
            node.addChildNode(dimension(SIMD3(-x - gap, 0, z + gap), SIMD3(-x - gap, h, z + gap), orange, text: texts[2]))
        }
        return node
    }

    private static func addEdges(_ lo: SIMD3<Float>, _ hi: SIMD3<Float>, flat: Bool, to mesh: inout Mesh) {
        let s = hi - lo
        let r: Float = min(0.003, max(0.001, min(s.x, s.z) * 0.05)) * (flat ? 2 : 1)
        func edge(_ a: SIMD3<Float>, _ b: SIMD3<Float>) {
            mesh.add(simd_min(a, b) - SIMD3(repeating: r), simd_max(a, b) + SIMD3(repeating: r))
        }
        let base = [SIMD2(lo.x, lo.z), SIMD2(hi.x, lo.z), SIMD2(hi.x, hi.z), SIMD2(lo.x, hi.z)]
        for i in 0..<4 {
            let a = base[i], b = base[(i + 1) % 4]
            edge(SIMD3(a.x, hi.y, a.y), SIMD3(b.x, hi.y, b.y))
            if flat { continue }
            edge(SIMD3(a.x, lo.y, a.y), SIMD3(b.x, lo.y, b.y))
            edge(SIMD3(a.x, lo.y, a.y), SIMD3(a.x, hi.y, a.y))
        }
    }

    // MARK: Paredes

    /// Contorno das paredes, portas e janelas da planta, para conferir o encaixe com o cômodo real.
    static func walls(_ plan: DrawnPlan) -> SCNNode {
        let node = SCNNode()
        func p(_ c: CGPoint, _ y: Double) -> SIMD3<Float> { SIMD3(Float(c.x), Float(y), Float(c.y)) }
        for wall in plan.walls where wall.length > 0.01 {
            node.addChildNode(line(p(wall.a, 0.005), p(wall.b, 0.005), width: 0.012, blue))
            node.addChildNode(line(p(wall.a, wall.height), p(wall.b, wall.height), blue))
            node.addChildNode(line(p(wall.a, 0), p(wall.a, wall.height), blue))
            node.addChildNode(line(p(wall.b, 0), p(wall.b, wall.height), blue))
        }
        for inset in plan.insets where inset.kind != .beam {
            guard let wall = plan.wall(inset.wallID), wall.length > 0.01, let c = plan.point(of: inset) else { continue }
            let ux = Double(wall.b.x - wall.a.x) / wall.length * inset.width / 2
            let uy = Double(wall.b.y - wall.a.y) / wall.length * inset.width / 2
            let a = CGPoint(x: Double(c.x) - ux, y: Double(c.y) - uy), b = CGPoint(x: Double(c.x) + ux, y: Double(c.y) + uy)
            let y0 = inset.sill, y1 = inset.sill + inset.height
            node.addChildNode(line(p(a, y0), p(a, y1), white))
            node.addChildNode(line(p(b, y0), p(b, y1), white))
            node.addChildNode(line(p(a, y1), p(b, y1), white))
            if y0 > 0.01 { node.addChildNode(line(p(a, y0), p(b, y0), white)) }
        }
        return node
    }
}

/// Lados do móvel que dá para puxar. O lado oposto fica parado.
enum ResizeHandle: CaseIterable {
    case left, right, back, front, top

    /// Sentido em que puxar aumenta o móvel, no sistema dele (x = largura, y = altura, z = profundidade).
    var direction: SIMD3<Float> {
        switch self {
        case .left: return SIMD3(-1, 0, 0)
        case .right: return SIMD3(1, 0, 0)
        case .back: return SIMD3(0, 0, -1)
        case .front: return SIMD3(0, 0, 1)
        case .top: return SIMD3(0, 1, 0)
        }
    }

    /// Posição da bolinha a partir do centro da base.
    func local(_ size: SIMD3<Float>) -> SIMD3<Float> {
        self == .top ? SIMD3(0, size.y, 0) : direction * size / 2 + SIMD3(0, size.y / 2, 0)
    }

    /// Móvel com este lado puxado `amount` metros.
    func resized(_ item: DrawnPlan.Item, by amount: Double) -> DrawnPlan.Item {
        var result = item
        func size(_ value: Double, least: Double) -> Double {
            // Centímetros inteiros: é a precisão que o AR consegue dar.
            min(max(((value + amount) * 100).rounded() / 100, least), 10)
        }
        switch self {
        case .left, .right:
            result.width = size(item.width, least: 0.05)
            result.center = item.point(Double(direction.x) * (result.width - item.width) / 2, 0)
        case .back, .front:
            result.depth = size(item.depth, least: 0.05)
            result.center = item.point(0, Double(direction.z) * (result.depth - item.depth) / 2)
        case .top:
            result.height = size(item.height, least: 0.01)
        }
        return result
    }
}
