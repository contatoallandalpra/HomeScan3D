import CoreGraphics
import Foundation
import RoomPlan
import simd

/// Um segmento visto de cima (parede, porta, janela, abertura), em metros.
struct PlanSegment {
    var a: CGPoint
    var b: CGPoint
    var length: Double
    var height: Double
    /// Altura da base em relação ao mundo (peitoril das janelas).
    var elevation: Double = 0

    var mid: CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
}

/// Contorno de um móvel visto de cima.
/// Cantos na ordem (-x,-z), (+x,-z), (+x,+z), (-x,+z) do sistema local do móvel,
/// o que permite desenhar símbolos (travesseiros, assento…) orientados.
struct PlanBox {
    var id: Int
    var corners: [CGPoint]
    var category: String
    var height: Double
    /// Altura da base em relação ao mundo.
    var elevation: Double = 0

    var name: String { PlanCatalog.name(category) }

    var center: CGPoint {
        let n = CGFloat(corners.count)
        return CGPoint(x: corners.reduce(0) { $0 + $1.x } / n, y: corners.reduce(0) { $0 + $1.y } / n)
    }

    /// Largura (eixo x local) e profundidade (eixo z local), em metros.
    var width: CGFloat { hypot(corners[1].x - corners[0].x, corners[1].y - corners[0].y) }
    var depth: CGFloat { hypot(corners[3].x - corners[0].x, corners[3].y - corners[0].y) }

    /// Ponto do móvel em coordenadas relativas: s ao longo da largura, t da profundidade (0…1).
    func local(_ s: CGFloat, _ t: CGFloat) -> CGPoint {
        let c0 = corners[0], c1 = corners[1], c3 = corners[3]
        return CGPoint(x: c0.x + (c1.x - c0.x) * s + (c3.x - c0.x) * t,
                       y: c0.y + (c1.y - c0.y) * s + (c3.y - c0.y) * t)
    }

    func contains(_ p: CGPoint) -> Bool {
        var inside = false
        var j = corners.count - 1
        for i in corners.indices {
            let a = corners[i], b = corners[j]
            if (a.y > p.y) != (b.y > p.y),
               p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x {
                inside.toggle()
            }
            j = i
        }
        return inside
    }
}

/// Piso de um cômodo: polígono, área e centro.
struct PlanArea {
    var polygon: [CGPoint]
    var area: Double
    var perimeter: Double
    var centroid: CGPoint
}

/// Medidas resumidas de um cômodo ou da casa.
struct PlanMeasurements {
    var area: Double?
    var perimeter: Double
    var ceilingHeight: Double?
    var width: Double
    var depth: Double
    var wallLengths: [Double]
    var doors: Int
    var windows: Int
    var objects: Int
}

/// Planta baixa 2D gerada a partir da geometria do RoomPlan.
/// Projeta tudo no plano do chão (x, z do mundo) e gira a planta
/// para que a parede mais longa fique na horizontal.
struct FloorPlan {
    private(set) var walls: [PlanSegment] = []
    private(set) var doors: [PlanSegment] = []
    private(set) var windows: [PlanSegment] = []
    private(set) var openings: [PlanSegment] = []
    private(set) var objects: [PlanBox] = []
    private(set) var areas: [PlanArea] = []
    /// Contorno do recuo de cada nicho, visto de cima.
    private(set) var niches: [PlanBox] = []
    /// Projeção de cada viga no chão (desenhada tracejada, como nas plantas).
    private(set) var beams: [PlanBox] = []

    /// Ângulo (radianos) aplicado ao mundo para chegar na planta.
    private(set) var rotation: Double = 0

    init(room: CapturedRoom) {
        self.init(geometry: ScanGeometry(room: room))
    }

    init(structure: CapturedStructure) {
        self.init(geometry: ScanGeometry(structure: structure))
    }

    /// `align`: gira a planta para a parede mais longa ficar na horizontal.
    /// Plantas desenhadas à mão não giram, para as coordenadas baterem com a edição.
    init(geometry g: ScanGeometry, align: Bool = true) {
        walls = g.walls.map(Self.segment)
        doors = g.doors.map(Self.segment)
        windows = g.windows.map(Self.segment)
        openings = g.openings.map(Self.segment)
        objects = g.objects.enumerated().map { Self.box($0.element, id: $0.offset) }
        niches = g.niches.map(Self.recess)
        beams = g.beams.map { Self.box($0, id: -1) }
        areas = Self.floorPolygons(g).map {
            PlanArea(polygon: $0, area: abs(Self.shoelace($0)), perimeter: Self.perimeter($0), centroid: Self.centroid($0))
        }

        // Alinha a parede mais longa com o eixo horizontal.
        // O ângulo é reduzido a ±45° para a planta nunca ficar de cabeça para baixo.
        if align, let longest = walls.max(by: { $0.length < $1.length }) {
            var angle = atan2(Double(longest.b.y - longest.a.y), Double(longest.b.x - longest.a.x))
            let quarter = Double.pi / 2
            angle -= (angle / quarter).rounded() * quarter
            if abs(angle) > 1e-6 {
                rotation = -angle
                rotate(by: rotation)
            }
        }
    }

    /// Pisos vistos de cima, em coordenadas do mundo (x, z), antes de girar.
    static func floorPolygons(_ g: ScanGeometry) -> [[CGPoint]] {
        let wallBounds = bounds(of: g.walls.map(segment).flatMap { [$0.a, $0.b] })
        return g.floors.compactMap { polygon(of: $0, near: wallBounds) }
    }

    /// Aplica os ajustes manuais aos móveis.
    func applying(_ edits: PlanEdits) -> FloorPlan {
        guard !edits.isEmpty else { return self }
        var copy = self
        copy.objects = objects.compactMap { box in
            guard !edits.removed.contains(box.id) else { return nil }
            var b = box
            let quarter = ((edits.turns[box.id] ?? 0) % 4 + 4) % 4
            if quarter != 0 {
                let c = box.center
                let angle = Double(quarter) * .pi / 2
                let cs = CGFloat(cos(angle)), sn = CGFloat(sin(angle))
                b.corners = box.corners.map {
                    let x = $0.x - c.x, y = $0.y - c.y
                    return CGPoint(x: c.x + x * cs - y * sn, y: c.y + x * sn + y * cs)
                }
            }
            if let o = edits.offsets[box.id] {
                b.corners = b.corners.map { CGPoint(x: $0.x + o.x, y: $0.y + o.y) }
            }
            return b
        }
        return copy
    }

    // MARK: - Medidas

    var measurements: PlanMeasurements {
        let wallLengths = walls.map(\.length)
        let totalArea = areas.reduce(0) { $0 + $1.area }
        let floorPerimeter = areas.reduce(0) { $0 + $1.perimeter }
        let box = bounds
        return PlanMeasurements(
            area: totalArea > 0.1 ? totalArea : nil,
            perimeter: floorPerimeter > 0.1 ? floorPerimeter : wallLengths.reduce(0, +),
            ceilingHeight: walls.map(\.height).max(),
            width: box.isNull ? 0 : Double(box.width),
            depth: box.isNull ? 0 : Double(box.height),
            wallLengths: wallLengths,
            doors: doors.count,
            windows: windows.count,
            objects: objects.count
        )
    }

    /// Retângulo que contém paredes e pisos, em metros.
    var bounds: CGRect {
        let points = walls.flatMap { [$0.a, $0.b] } + areas.flatMap(\.polygon)
        return Self.bounds(of: points.isEmpty ? objects.flatMap(\.corners) : points)
    }

    var isEmpty: Bool { walls.isEmpty && areas.isEmpty && objects.isEmpty }

    // MARK: - Geometria

    private static func project(_ transform: simd_float4x4, _ local: SIMD3<Float>) -> CGPoint {
        let p = transform * SIMD4<Float>(local, 1)
        return CGPoint(x: Double(p.x), y: Double(p.z))
    }

    private static func segment(_ surface: ScanElement) -> PlanSegment {
        let half = surface.dimensions.x / 2
        return PlanSegment(
            a: project(surface.transform, SIMD3(-half, 0, 0)),
            b: project(surface.transform, SIMD3(half, 0, 0)),
            length: Double(surface.dimensions.x),
            height: Double(surface.dimensions.y),
            elevation: Double(surface.transform.columns.3.y - surface.dimensions.y / 2)
        )
    }

    private static func box(_ object: ScanElement, id: Int) -> PlanBox {
        let w = object.dimensions.x / 2
        let d = object.dimensions.z / 2
        let corners = [SIMD3<Float>(-w, 0, -d), SIMD3(w, 0, -d), SIMD3(w, 0, d), SIMD3(-w, 0, d)]
        return PlanBox(
            id: id,
            corners: corners.map { project(object.transform, $0) },
            category: object.category,
            height: Double(object.dimensions.y),
            elevation: Double(object.transform.columns.3.y - object.dimensions.y / 2)
        )
    }

    /// Recuo atrás da parede: da face interna (z = -5 cm) até a profundidade do nicho.
    private static func recess(_ e: ScanElement) -> PlanBox {
        let w = e.dimensions.x / 2, front: Float = -0.05, back = front + e.dimensions.z
        let corners = [SIMD3<Float>(-w, 0, front), SIMD3(w, 0, front), SIMD3(w, 0, back), SIMD3(-w, 0, back)]
        return PlanBox(id: -1, corners: corners.map { project(e.transform, $0) },
                       category: "niche", height: Double(e.dimensions.y))
    }

    private static func polygon(of floor: ScanElement, near wallBounds: CGRect) -> [CGPoint]? {
        var local = floor.polygon
        if local.count < 3 {
            let w = floor.dimensions.x / 2
            // O piso é um plano; usa o eixo local com a maior dimensão restante.
            if floor.dimensions.z > floor.dimensions.y {
                let d = floor.dimensions.z / 2
                local = [SIMD3(-w, 0, -d), SIMD3(w, 0, -d), SIMD3(w, 0, d), SIMD3(-w, 0, d)]
            } else {
                let d = floor.dimensions.y / 2
                local = [SIMD3(-w, -d, 0), SIMD3(w, -d, 0), SIMD3(w, d, 0), SIMD3(-w, d, 0)]
            }
        }

        var polygon = local.map { project(floor.transform, $0) }

        // Segurança: se o polígono transformado cair longe das paredes,
        // mas os pontos crus caírem dentro, os cantos já estavam no sistema do mundo.
        if !wallBounds.isNull, !wallBounds.isEmpty {
            let margin = wallBounds.insetBy(dx: -1, dy: -1)
            let raw = local.map { CGPoint(x: Double($0.x), y: Double($0.z)) }
            if !margin.contains(centroid(polygon)), margin.contains(centroid(raw)), abs(shoelace(raw)) > 0.1 {
                polygon = raw
            }
        }

        guard abs(shoelace(polygon)) > 0.05 else { return nil }
        return polygon
    }

    private mutating func rotate(by angle: Double) {
        let c = cos(angle), s = sin(angle)
        func rp(_ p: CGPoint) -> CGPoint {
            let x = Double(p.x), y = Double(p.y)
            return CGPoint(x: x * c - y * s, y: x * s + y * c)
        }
        func rs(_ seg: PlanSegment) -> PlanSegment {
            var copy = seg
            copy.a = rp(seg.a)
            copy.b = rp(seg.b)
            return copy
        }
        walls = walls.map(rs)
        doors = doors.map(rs)
        windows = windows.map(rs)
        openings = openings.map(rs)
        objects = objects.map { var b = $0; b.corners = $0.corners.map(rp); return b }
        niches = niches.map { var b = $0; b.corners = $0.corners.map(rp); return b }
        beams = beams.map { var b = $0; b.corners = $0.corners.map(rp); return b }
        areas = areas.map {
            PlanArea(polygon: $0.polygon.map(rp), area: $0.area, perimeter: $0.perimeter, centroid: rp($0.centroid))
        }
    }

    private static func bounds(of points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .null }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func shoelace(_ p: [CGPoint]) -> Double {
        guard p.count >= 3 else { return 0 }
        var sum = 0.0
        for i in p.indices {
            let j = (i + 1) % p.count
            sum += Double(p[i].x * p[j].y - p[j].x * p[i].y)
        }
        return sum / 2
    }

    private static func perimeter(_ p: [CGPoint]) -> Double {
        guard p.count >= 2 else { return 0 }
        var sum = 0.0
        for i in p.indices {
            let j = (i + 1) % p.count
            sum += Double(hypot(p[j].x - p[i].x, p[j].y - p[i].y))
        }
        return sum
    }

    private static func centroid(_ p: [CGPoint]) -> CGPoint {
        guard !p.isEmpty else { return .zero }
        let n = Double(p.count)
        let sx = p.reduce(0.0) { $0 + Double($1.x) }
        let sy = p.reduce(0.0) { $0 + Double($1.y) }
        return CGPoint(x: sx / n, y: sy / n)
    }

}

// MARK: - Formatação

enum PlanFormat {
    static func meters(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2))) + " m"
    }

    static func squareMeters(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1))) + " m²"
    }

    /// Linhas de texto com as medidas, usadas na tela e no PDF.
    static func lines(_ m: PlanMeasurements) -> [(String, String)] {
        var rows: [(String, String)] = []
        rows.append(("Área do piso", m.area.map(squareMeters) ?? "não detectada"))
        rows.append(("Perímetro", meters(m.perimeter)))
        if let h = m.ceilingHeight { rows.append(("Pé-direito", meters(h))) }
        rows.append(("Dimensões", meters(m.width) + " × " + meters(m.depth)))
        rows.append(("Paredes", "\(m.wallLengths.count)"))
        rows.append(("Portas / janelas", "\(m.doors) / \(m.windows)"))
        rows.append(("Móveis", "\(m.objects)"))
        return rows
    }

    /// Resumo de uma linha para a lista de cômodos.
    static func summary(_ m: PlanMeasurements) -> String {
        var parts: [String] = []
        if let a = m.area { parts.append(squareMeters(a)) }
        parts.append(meters(m.width) + " × " + meters(m.depth))
        if let h = m.ceilingHeight { parts.append("pé-direito " + meters(h)) }
        return parts.joined(separator: " · ")
    }
}
