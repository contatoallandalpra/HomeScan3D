import Foundation
import simd

/// Apartamento de exemplo, montado à mão, para ver as telas sem escanear.
/// x para a direita, z para baixo (vista de cima), em metros.
enum SampleApartment {
    static let geometry: ScanGeometry = build()

    private static let height: Float = 2.6

    private static func build() -> ScanGeometry {
        let p = { (x: Float, z: Float) in SIMD2<Float>(x, z) }

        // Paredes
        let top1 = (p(0, 0), p(4.5, 0))
        let top2 = (p(4.5, 0), p(9, 0))
        let right = (p(9, 0), p(9, 7))
        let bottom = (p(9, 7), p(0, 7))
        let left = (p(0, 7), p(0, 0))
        let middle = (p(4.5, 0), p(4.5, 7))
        let bath1 = (p(4.5, 3), p(9, 3))
        let bath2 = (p(4.5, 4.4), p(9, 4.4))
        let walls = [top1, top2, right, bottom, left, middle, bath1, bath2].map { wall($0.0, $0.1) }

        // Portas: distância a partir do início da parede
        let doors = [
            inset(bottom, at: 6.7, width: 0.9, height: 2.1, centerY: 1.05),   // entrada
            inset(middle, at: 2.3, width: 0.8, height: 2.1, centerY: 1.05),   // quarto 1
            inset(middle, at: 3.7, width: 0.7, height: 2.1, centerY: 1.05),   // banheiro
            inset(middle, at: 5.1, width: 0.8, height: 2.1, centerY: 1.05),   // quarto 2
        ]

        let windows = [
            inset(top1, at: 1.8, width: 1.4, height: 1.2, centerY: 1.5),
            inset(top2, at: 2.0, width: 1.2, height: 1.2, centerY: 1.5),
            inset(left, at: 3.4, width: 1.6, height: 1.2, centerY: 1.5),
            inset(right, at: 3.7, width: 0.6, height: 0.6, centerY: 1.8),
            inset(right, at: 5.6, width: 1.2, height: 1.2, centerY: 1.5),
        ]

        let floors = [
            floor([p(0, 0), p(4.5, 0), p(4.5, 7), p(0, 7)]),
            floor([p(4.5, 0), p(9, 0), p(9, 3), p(4.5, 3)]),
            floor([p(4.5, 3), p(9, 3), p(9, 4.4), p(4.5, 4.4)]),
            floor([p(4.5, 4.4), p(9, 4.4), p(9, 7), p(4.5, 7)]),
        ]

        let half = Float.pi / 2
        let objects = [
            object("storage", x: 1.3, z: 0.3, w: 1.6, h: 0.6, d: 0.45),
            object("television", x: 1.3, z: 0.15, w: 1.2, h: 0.7, d: 0.12, y: 0.95),
            object("stove", x: 3.0, z: 0.35, w: 0.6, h: 0.9, d: 0.6),
            object("refrigerator", x: 3.85, z: 0.4, w: 0.7, h: 1.8, d: 0.7),
            object("table", x: 2.2, z: 3.9, w: 1.2, h: 0.75, d: 0.8),
            object("chair", x: 2.2, z: 3.2, w: 0.45, h: 0.9, d: 0.45, yaw: .pi),
            object("chair", x: 2.2, z: 4.6, w: 0.45, h: 0.9, d: 0.45),
            object("sofa", x: 2.0, z: 6.0, w: 2.1, h: 0.8, d: 0.9, yaw: .pi),
            object("bed", x: 6.9, z: 1.2, w: 1.6, h: 0.5, d: 2.0),
            object("storage", x: 5.3, z: 2.65, w: 1.0, h: 2.0, d: 0.55, yaw: .pi),
            object("bathtub", x: 5.45, z: 3.7, w: 1.6, h: 0.55, d: 0.75),
            object("sink", x: 7.0, z: 3.3, w: 0.6, h: 0.85, d: 0.45),
            object("toilet", x: 8.55, z: 3.7, w: 0.4, h: 0.75, d: 0.65, yaw: -half),
            object("bed", x: 7.75, z: 5.7, w: 1.4, h: 0.5, d: 2.0, yaw: -half),
            object("storage", x: 5.2, z: 6.65, w: 0.9, h: 0.6, d: 0.5, yaw: .pi),
        ]

        return ScanGeometry(walls: walls, doors: doors, windows: windows,
                            openings: [], objects: objects, floors: floors)
    }

    /// Matriz com o eixo x local apontando de `a` para `b` no chão.
    private static func frame(from a: SIMD2<Float>, to b: SIMD2<Float>, center: SIMD3<Float>) -> simd_float4x4 {
        let d = b - a
        let theta = atan2(-d.y, d.x)
        var m = simd_float4x4(simd_quatf(angle: theta, axis: SIMD3(0, 1, 0)))
        m.columns.3 = SIMD4(center.x, center.y, center.z, 1)
        return m
    }

    private static func wall(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> ScanElement {
        let mid = (a + b) / 2
        return ScanElement(transform: frame(from: a, to: b, center: SIMD3(mid.x, height / 2, mid.y)),
                           dimensions: SIMD3(simd_length(b - a), height, 0))
    }

    private static func inset(_ wall: (SIMD2<Float>, SIMD2<Float>), at distance: Float,
                              width: Float, height: Float, centerY: Float) -> ScanElement {
        let dir = simd_normalize(wall.1 - wall.0)
        let c = wall.0 + dir * distance
        return ScanElement(transform: frame(from: wall.0, to: wall.1, center: SIMD3(c.x, centerY, c.y)),
                           dimensions: SIMD3(width, height, 0))
    }

    private static func floor(_ points: [SIMD2<Float>]) -> ScanElement {
        ScanElement(transform: matrix_identity_float4x4, dimensions: .zero,
                    polygon: points.map { SIMD3($0.x, 0, $0.y) })
    }

    private static func object(_ category: String, x: Float, z: Float, w: Float, h: Float, d: Float,
                               y: Float? = nil, yaw: Float = 0) -> ScanElement {
        var m = simd_float4x4(simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)))
        m.columns.3 = SIMD4(x, y ?? h / 2, z, 1)
        return ScanElement(transform: m, dimensions: SIMD3(w, h, d), category: category)
    }
}
