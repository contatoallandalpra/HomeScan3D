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

    var mid: CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
}

/// Contorno de um móvel visto de cima.
struct PlanBox {
    var corners: [CGPoint]
    var name: String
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

    init(room: CapturedRoom) {
        self.init(
            walls: room.walls, doors: room.doors, windows: room.windows,
            openings: room.openings, objects: room.objects, floors: room.floors
        )
    }

    init(structure: CapturedStructure) {
        self.init(
            walls: structure.walls, doors: structure.doors, windows: structure.windows,
            openings: structure.openings, objects: structure.objects, floors: structure.floors
        )
    }

    private init(
        walls: [CapturedRoom.Surface],
        doors: [CapturedRoom.Surface],
        windows: [CapturedRoom.Surface],
        openings: [CapturedRoom.Surface],
        objects: [CapturedRoom.Object],
        floors: [CapturedRoom.Surface]
    ) {
        self.walls = walls.map(Self.segment)
        self.doors = doors.map(Self.segment)
        self.windows = windows.map(Self.segment)
        self.openings = openings.map(Self.segment)
        self.objects = objects.map(Self.box)

        let wallBounds = Self.bounds(of: self.walls.flatMap { [$0.a, $0.b] })
        self.areas = floors.compactMap { Self.area(of: $0, near: wallBounds) }

        // Alinha a parede mais longa com o eixo horizontal.
        if let longest = self.walls.max(by: { $0.length < $1.length }) {
            let angle = atan2(Double(longest.b.y - longest.a.y), Double(longest.b.x - longest.a.x))
            rotate(by: -angle)
        }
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

    private static func segment(_ surface: CapturedRoom.Surface) -> PlanSegment {
        let half = surface.dimensions.x / 2
        return PlanSegment(
            a: project(surface.transform, SIMD3(-half, 0, 0)),
            b: project(surface.transform, SIMD3(half, 0, 0)),
            length: Double(surface.dimensions.x),
            height: Double(surface.dimensions.y)
        )
    }

    private static func box(_ object: CapturedRoom.Object) -> PlanBox {
        let w = object.dimensions.x / 2
        let d = object.dimensions.z / 2
        let corners = [SIMD3<Float>(-w, 0, -d), SIMD3(w, 0, -d), SIMD3(w, 0, d), SIMD3(-w, 0, d)]
        return PlanBox(
            corners: corners.map { project(object.transform, $0) },
            name: objectName(object.category)
        )
    }

    private static func area(of floor: CapturedRoom.Surface, near wallBounds: CGRect) -> PlanArea? {
        var local = floor.polygonCorners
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

        let area = abs(shoelace(polygon))
        guard area > 0.05 else { return nil }
        return PlanArea(polygon: polygon, area: area, perimeter: perimeter(polygon), centroid: centroid(polygon))
    }

    private mutating func rotate(by angle: Double) {
        let c = cos(angle), s = sin(angle)
        func rp(_ p: CGPoint) -> CGPoint {
            let x = Double(p.x), y = Double(p.y)
            return CGPoint(x: x * c - y * s, y: x * s + y * c)
        }
        func rs(_ seg: PlanSegment) -> PlanSegment {
            PlanSegment(a: rp(seg.a), b: rp(seg.b), length: seg.length, height: seg.height)
        }
        walls = walls.map(rs)
        doors = doors.map(rs)
        windows = windows.map(rs)
        openings = openings.map(rs)
        objects = objects.map { PlanBox(corners: $0.corners.map(rp), name: $0.name) }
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

    private static func objectName(_ category: CapturedRoom.Object.Category) -> String {
        let names: [String: String] = [
            "storage": "Armário", "refrigerator": "Geladeira", "stove": "Fogão", "bed": "Cama",
            "sink": "Pia", "washerDryer": "Lavadora", "toilet": "Vaso", "bathtub": "Banheira",
            "oven": "Forno", "dishwasher": "Lava-louças", "table": "Mesa", "sofa": "Sofá",
            "chair": "Cadeira", "fireplace": "Lareira", "television": "TV", "stairs": "Escada",
        ]
        let key = String(describing: category)
        return names[key] ?? key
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
