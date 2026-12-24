import CoreGraphics
import Foundation
import simd

/// Encaixe da planta no cômodo real: leva (x, y) da planta para (x, z) do mundo do ARKit.
/// Vista de cima, a planta usa y para baixo, igual ao z do mundo; por isso basta girar e mover.
struct PlanAlignment: Equatable {
    /// Ângulo (radianos) somado aos ângulos da planta para chegar ao mundo.
    var angle: Double = 0
    var tx: Double = 0
    var tz: Double = 0

    /// Alinha a parede a→b da planta com os dois cantos marcados no chão.
    /// Usa o ponto médio, para dividir entre as pontas o erro de medição.
    init(planA: CGPoint, planB: CGPoint, worldA: CGPoint, worldB: CGPoint) {
        let plan = atan2(Double(planB.y - planA.y), Double(planB.x - planA.x))
        let world = atan2(Double(worldB.y - worldA.y), Double(worldB.x - worldA.x))
        self.init(angle: world - plan,
                  plan: CGPoint(x: (planA.x + planB.x) / 2, y: (planA.y + planB.y) / 2),
                  world: CGPoint(x: (worldA.x + worldB.x) / 2, y: (worldA.y + worldB.y) / 2))
    }

    /// Coloca o ponto `plan` da planta sobre o ponto `world` do chão, com o giro dado.
    init(angle: Double, plan: CGPoint, world: CGPoint) {
        self.angle = angle
        let c = cos(angle), s = sin(angle)
        tx = Double(world.x) - (Double(plan.x) * c - Double(plan.y) * s)
        tz = Double(world.y) - (Double(plan.x) * s + Double(plan.y) * c)
    }

    init() {}

    func toWorld(_ p: CGPoint) -> CGPoint {
        let c = cos(angle), s = sin(angle), x = Double(p.x), y = Double(p.y)
        return CGPoint(x: x * c - y * s + tx, y: x * s + y * c + tz)
    }

    func toPlan(_ p: CGPoint) -> CGPoint {
        let c = cos(angle), s = sin(angle), x = Double(p.x) - tx, y = Double(p.y) - tz
        return CGPoint(x: x * c + y * s, y: -x * s + y * c)
    }

    /// Giro equivalente no SceneKit, onde o sentido em torno de Y é o oposto.
    var orientation: simd_quatf { simd_quatf(angle: Float(-angle), axis: SIMD3(0, 1, 0)) }
}

extension DrawnPlan.Item {
    var base: Double { elevation ?? 0 }

    /// Ponto do móvel (u ao longo da largura, v da profundidade, em metros a partir do centro) na planta.
    func point(_ u: Double, _ v: Double) -> CGPoint {
        let c = cos(angle), s = sin(angle)
        return CGPoint(x: Double(center.x) + u * c - v * s, y: Double(center.y) + u * s + v * c)
    }

    var corners: [CGPoint] {
        [point(-width / 2, -depth / 2), point(width / 2, -depth / 2),
         point(width / 2, depth / 2), point(-width / 2, depth / 2)]
    }
}

/// Distância livre de um lado do móvel até a parede ou o móvel mais próximo.
struct Clearance {
    let from: CGPoint
    let to: CGPoint
    var distance: Double { Double(hypot(to.x - from.x, to.y - from.y)) }

    static func around(_ index: Int, in plan: DrawnPlan, limit: Double = 6) -> [Clearance] {
        guard plan.items.indices.contains(index) else { return [] }
        let item = plan.items[index]
        var obstacles = plan.walls.map { ($0.a, $0.b) }
        for (i, other) in plan.items.enumerated() where i != index {
            // Só conta quem ocupa a mesma faixa de altura (a TV na parede não bloqueia o rack).
            guard other.base < item.base + max(item.height, 0.05),
                  item.base < other.base + max(other.height, 0.05) else { continue }
            let c = other.corners
            for k in 0..<4 { obstacles.append((c[k], c[(k + 1) % 4])) }
        }
        let sides = [(item.width / 2, 0.0), (-item.width / 2, 0.0), (0.0, item.depth / 2), (0.0, -item.depth / 2)]
        return sides.compactMap { u, v in
            let start = item.point(u, v)
            let dx = Double(start.x - item.center.x), dy = Double(start.y - item.center.y)
            let length = hypot(dx, dy)
            guard length > 0.001 else { return nil }
            let direction = CGPoint(x: dx / length, y: dy / length)
            let nearest = obstacles.compactMap { hit(from: start, direction: direction, $0.0, $0.1) }.min()
            guard let nearest, nearest > 0.02, nearest < limit else { return nil }
            return Clearance(from: start, to: CGPoint(x: Double(start.x) + Double(direction.x) * nearest,
                                                      y: Double(start.y) + Double(direction.y) * nearest))
        }
    }

    /// Distância ao longo do raio até o segmento a–b.
    private static func hit(from p: CGPoint, direction d: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double? {
        let ex = Double(b.x - a.x), ey = Double(b.y - a.y)
        let ax = Double(a.x - p.x), ay = Double(a.y - p.y)
        let det = ex * Double(d.y) - ey * Double(d.x)
        guard abs(det) > 1e-9 else { return nil }
        let t = (ex * ay - ey * ax) / det
        let s = (Double(d.x) * ay - Double(d.y) * ax) / det
        return t >= 0 && s >= 0 && s <= 1 ? t : nil
    }
}
