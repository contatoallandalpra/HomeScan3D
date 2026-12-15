import CoreGraphics
import Foundation
import simd

/// Planta editável à mão: paredes, portas/janelas presas às paredes e móveis.
/// Coordenadas em metros no plano da planta (x para a direita, y para baixo),
/// que viram (x, z) no 3D. Serve para plantas criadas do zero e para scans
/// cujas paredes foram ajustadas.
struct DrawnPlan: Codable, Equatable {
    struct Wall: Codable, Equatable, Identifiable {
        var id = UUID()
        var a: CGPoint
        var b: CGPoint
        var height: Double = 2.6

        var length: Double { Double(hypot(b.x - a.x, b.y - a.y)) }
    }

    enum InsetKind: String, Codable {
        case door, window, opening

        var name: String {
            switch self {
            case .door: return "Porta"
            case .window: return "Janela"
            case .opening: return "Vão"
            }
        }
    }

    /// Porta, janela ou vão numa parede. `position` é a distância do início
    /// da parede (ponto a) até o centro do vão.
    struct Inset: Codable, Equatable, Identifiable {
        var id = UUID()
        var wallID: UUID
        var kind: InsetKind
        var position: Double
        var width: Double
        var height: Double
        /// Altura do peitoril (0 para portas).
        var sill: Double
    }

    /// Móvel visto de cima. `angle` é a direção do eixo da largura, em radianos.
    struct Item: Codable, Equatable {
        var category: String
        var center: CGPoint
        var width: Double
        var depth: Double
        var height: Double
        var angle: Double
    }

    var walls: [Wall] = []
    var insets: [Inset] = []
    var items: [Item] = []

    // MARK: - Modelos prontos

    /// Retângulo com as medidas pedidas (ou vazio, se largura/profundidade forem 0).
    static func rectangle(width: Double, depth: Double, height: Double = 2.6) -> DrawnPlan {
        guard width > 0.1, depth > 0.1 else { return DrawnPlan() }
        let p = [CGPoint(x: 0, y: 0), CGPoint(x: width, y: 0), CGPoint(x: width, y: depth), CGPoint(x: 0, y: depth)]
        var plan = DrawnPlan()
        for i in 0..<4 {
            plan.walls.append(Wall(a: p[i], b: p[(i + 1) % 4], height: height))
        }
        return plan
    }

    /// Converte uma planta escaneada (já com os ajustes de móveis) em planta editável.
    init(from plan: FloorPlan) {
        // Junta pontas de paredes próximas para fechar os cantos do scan.
        var joints: [CGPoint] = []
        func joint(_ p: CGPoint) -> CGPoint {
            if let q = joints.first(where: { hypot($0.x - p.x, $0.y - p.y) < 0.15 }) { return q }
            joints.append(p)
            return p
        }
        walls = plan.walls.map { Wall(a: joint($0.a), b: joint($0.b), height: $0.height) }

        let floorY = plan.walls.map(\.elevation).min() ?? 0
        let candidates = walls
        func attach(_ s: PlanSegment, kind: InsetKind) -> Inset? {
            var best: (wall: Wall, t: Double, dist: Double)?
            for w in candidates {
                let len = w.length
                guard len > 0.01 else { continue }
                let ux = Double(w.b.x - w.a.x) / len, uy = Double(w.b.y - w.a.y) / len
                let mx = Double(s.mid.x - w.a.x), my = Double(s.mid.y - w.a.y)
                let t = mx * ux + my * uy
                let dist = abs(mx * uy - my * ux)
                guard t > -0.1, t < len + 0.1, dist < 0.4 else { continue }
                if let current = best, current.dist <= dist { continue }
                best = (w, t, dist)
            }
            guard let best else { return nil }
            return Inset(wallID: best.wall.id, kind: kind,
                         position: min(max(best.t, 0), best.wall.length),
                         width: s.length, height: s.height,
                         sill: kind == .window ? max(0, s.elevation - floorY) : 0)
        }
        var found: [Inset] = []
        for s in plan.doors { if let i = attach(s, kind: .door) { found.append(i) } }
        for s in plan.windows { if let i = attach(s, kind: .window) { found.append(i) } }
        for s in plan.openings { if let i = attach(s, kind: .opening) { found.append(i) } }
        insets = found

        items = plan.objects.map { box in
            let c0 = box.corners[0], c1 = box.corners[1]
            return Item(category: box.category, center: box.center,
                        width: Double(box.width), depth: Double(box.depth), height: box.height,
                        angle: atan2(Double(c1.y - c0.y), Double(c1.x - c0.x)))
        }
    }

    init() {}

    // MARK: - Edição

    func wall(_ id: UUID) -> Wall? { walls.first { $0.id == id } }

    /// Move todas as pontas de parede que estão em `from` para `to`
    /// (as paredes ligadas continuam ligadas).
    mutating func moveJoint(from: CGPoint, to: CGPoint) {
        for i in walls.indices {
            if hypot(walls[i].a.x - from.x, walls[i].a.y - from.y) < 0.02 { walls[i].a = to }
            if hypot(walls[i].b.x - from.x, walls[i].b.y - from.y) < 0.02 { walls[i].b = to }
        }
        clampInsets()
    }

    /// Muda o comprimento mantendo o início (a) e levando junto as paredes ligadas ao fim (b).
    mutating func setLength(_ length: Double, of id: UUID) {
        guard let w = wall(id), w.length > 0.01, length > 0.05 else { return }
        let ux = (w.b.x - w.a.x) / CGFloat(w.length), uy = (w.b.y - w.a.y) / CGFloat(w.length)
        let newB = CGPoint(x: w.a.x + ux * CGFloat(length), y: w.a.y + uy * CGFloat(length))
        moveJoint(from: w.b, to: newB)
    }

    mutating func removeWall(_ id: UUID) {
        walls.removeAll { $0.id == id }
        insets.removeAll { $0.wallID == id }
    }

    mutating func addInset(_ kind: InsetKind, to wallID: UUID) {
        guard let w = wall(wallID) else { return }
        let width: Double = kind == .window ? 1.2 : 0.8
        let inset = Inset(wallID: wallID, kind: kind, position: w.length / 2,
                          width: min(width, max(w.length - 0.1, 0.3)),
                          height: kind == .window ? 1.2 : 2.1,
                          sill: kind == .window ? 0.9 : 0)
        insets.append(inset)
    }

    /// Mantém portas e janelas dentro das paredes depois de mudar medidas.
    mutating func clampInsets() {
        for i in insets.indices {
            guard let w = wall(insets[i].wallID) else { continue }
            let half = min(insets[i].width, w.length) / 2
            insets[i].position = min(max(insets[i].position, half), max(w.length - half, half))
        }
    }

    /// Centro de um vão no plano da planta.
    func point(of inset: Inset) -> CGPoint? {
        guard let w = wall(inset.wallID), w.length > 0.01 else { return nil }
        let t = CGFloat(inset.position / w.length)
        return CGPoint(x: w.a.x + (w.b.x - w.a.x) * t, y: w.a.y + (w.b.y - w.a.y) * t)
    }

    // MARK: - Geometria

    func geometry() -> ScanGeometry {
        var g = ScanGeometry()
        for w in walls where w.length > 0.01 {
            let mid = CGPoint(x: (w.a.x + w.b.x) / 2, y: (w.a.y + w.b.y) / 2)
            g.walls.append(ScanElement(
                transform: Self.frame(from: w.a, to: w.b, center: SIMD3(Float(mid.x), Float(w.height / 2), Float(mid.y))),
                dimensions: SIMD3(Float(w.length), Float(w.height), 0)))
        }
        for inset in insets {
            guard let w = wall(inset.wallID), let c = point(of: inset) else { continue }
            let element = ScanElement(
                transform: Self.frame(from: w.a, to: w.b,
                                      center: SIMD3(Float(c.x), Float(inset.sill + inset.height / 2), Float(c.y))),
                dimensions: SIMD3(Float(inset.width), Float(inset.height), 0))
            switch inset.kind {
            case .door: g.doors.append(element)
            case .window: g.windows.append(element)
            case .opening: g.openings.append(element)
            }
        }
        for item in items {
            var m = simd_float4x4(simd_quatf(angle: Float(-item.angle), axis: SIMD3(0, 1, 0)))
            m.columns.3 = SIMD4(Float(item.center.x), Float(item.height / 2), Float(item.center.y), 1)
            g.objects.append(ScanElement(transform: m,
                                         dimensions: SIMD3(Float(item.width), Float(item.height), Float(item.depth)),
                                         category: item.category))
        }
        for face in Self.rooms(walls.map { ($0.a, $0.b) }) {
            g.floors.append(ScanElement(transform: matrix_identity_float4x4, dimensions: .zero,
                                        polygon: face.map { SIMD3(Float($0.x), 0, Float($0.y)) }))
        }
        return g
    }

    private static func frame(from a: CGPoint, to b: CGPoint, center: SIMD3<Float>) -> simd_float4x4 {
        let theta = Float(atan2(-Double(b.y - a.y), Double(b.x - a.x)))
        var m = simd_float4x4(simd_quatf(angle: theta, axis: SIMD3(0, 1, 0)))
        m.columns.3 = SIMD4(center, 1)
        return m
    }

    /// Cômodos fechados formados pelas paredes (faces do grafo de paredes).
    static func rooms(_ segments: [(CGPoint, CGPoint)], tolerance: CGFloat = 0.03) -> [[CGPoint]] {
        var verts: [CGPoint] = []
        func vid(_ p: CGPoint) -> Int {
            if let i = verts.firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) < tolerance }) { return i }
            verts.append(p)
            return verts.count - 1
        }
        let segs = segments.map { (vid($0.0), vid($0.1)) }

        // Divide as paredes onde outra parede encosta no meio (junção em T).
        var edges = Set<[Int]>()
        for (i, j) in segs where i != j {
            let a = verts[i], b = verts[j]
            let l2 = (b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)
            guard l2 > 0 else { continue }
            var pts: [(CGFloat, Int)] = [(0, i), (1, j)]
            for (k, v) in verts.enumerated() where k != i && k != j {
                let t = ((v.x - a.x) * (b.x - a.x) + (v.y - a.y) * (b.y - a.y)) / l2
                guard t > 0.001, t < 0.999 else { continue }
                let px = a.x + t * (b.x - a.x), py = a.y + t * (b.y - a.y)
                if hypot(px - v.x, py - v.y) < tolerance { pts.append((t, k)) }
            }
            pts.sort { $0.0 < $1.0 }
            for k in 1..<pts.count where pts[k - 1].1 != pts[k].1 {
                let u = pts[k - 1].1, w = pts[k].1
                edges.insert([min(u, w), max(u, w)])
            }
        }

        var adj: [Int: Set<Int>] = [:]
        for e in edges {
            adj[e[0], default: []].insert(e[1])
            adj[e[1], default: []].insert(e[0])
        }
        // Remove pontas soltas.
        var changed = true
        while changed {
            changed = false
            for (v, n) in adj where n.count < 2 {
                for w in n { adj[w]?.remove(v) }
                adj[v] = nil
                changed = true
            }
        }

        func angle(_ u: Int, _ w: Int) -> CGFloat { atan2(verts[w].y - verts[u].y, verts[w].x - verts[u].x) }
        var order: [Int: [Int]] = [:]
        for (v, n) in adj { order[v] = n.sorted { angle(v, $0) < angle(v, $1) } }

        var seen = Set<[Int]>()
        var result: [[CGPoint]] = []
        for (u, n) in adj {
            for w in n where !seen.contains([u, w]) {
                var cycle: [Int] = []
                var a = u, b = w, steps = 0
                while !seen.contains([a, b]), steps < 2000 {
                    seen.insert([a, b])
                    cycle.append(a)
                    guard let list = order[b], let i = list.firstIndex(of: a) else { break }
                    let c = list[(i - 1 + list.count) % list.count]
                    a = b; b = c; steps += 1
                }
                let pts = cycle.map { verts[$0] }
                guard pts.count >= 3 else { continue }
                var area: CGFloat = 0
                for k in pts.indices {
                    let p = pts[k], q = pts[(k + 1) % pts.count]
                    area += p.x * q.y - q.x * p.y
                }
                // Faces internas têm área positiva; a externa, negativa.
                if area / 2 > 0.2 { result.append(pts) }
            }
        }
        return result
    }
}
