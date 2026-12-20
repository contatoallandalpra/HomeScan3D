import Foundation
import RoomPlan
import simd

/// Uma peça do scan (parede, porta, janela, piso ou móvel) em coordenadas do mundo.
/// Espelha o que o RoomPlan entrega, mas pode ser criada à mão (apartamento de exemplo).
struct ScanElement {
    var transform: simd_float4x4
    /// x = largura, y = altura, z = profundidade (em metros).
    var dimensions: SIMD3<Float>
    /// Cantos do polígono, no sistema local do `transform` (pisos).
    var polygon: [SIMD3<Float>] = []
    /// Categoria do móvel ("bed", "sofa"…). Vazio para superfícies.
    var category: String = ""
}

/// Geometria completa de um cômodo ou da casa montada.
struct ScanGeometry {
    var walls: [ScanElement] = []
    var doors: [ScanElement] = []
    var windows: [ScanElement] = []
    var openings: [ScanElement] = []
    var objects: [ScanElement] = []
    var floors: [ScanElement] = []
    /// Nichos rebaixados na parede (o RoomPlan não detecta; vêm da edição).
    /// Eixo local: x = largura, y = altura, +z aponta para fora do cômodo; dimensions.z = profundidade.
    var niches: [ScanElement] = []
    /// Vigas e rebaixos de teto (o RoomPlan não detecta; vêm da edição).
    /// Eixo local: x = comprimento, y = altura que desce do teto, z = largura.
    var beams: [ScanElement] = []
}

extension ScanGeometry {
    init(room: CapturedRoom) {
        self.init(
            walls: room.walls.map(ScanElement.init(surface:)),
            doors: room.doors.map(ScanElement.init(surface:)),
            windows: room.windows.map(ScanElement.init(surface:)),
            openings: room.openings.map(ScanElement.init(surface:)),
            objects: room.objects.map(ScanElement.init(object:)),
            floors: room.floors.map(ScanElement.init(surface:))
        )
    }

    init(structure: CapturedStructure) {
        self.init(
            walls: structure.walls.map(ScanElement.init(surface:)),
            doors: structure.doors.map(ScanElement.init(surface:)),
            windows: structure.windows.map(ScanElement.init(surface:)),
            openings: structure.openings.map(ScanElement.init(surface:)),
            objects: structure.objects.map(ScanElement.init(object:)),
            floors: structure.floors.map(ScanElement.init(surface:))
        )
    }
}

extension ScanElement {
    init(surface: CapturedRoom.Surface) {
        self.init(transform: surface.transform, dimensions: surface.dimensions, polygon: surface.polygonCorners)
    }

    init(object: CapturedRoom.Object) {
        self.init(transform: object.transform, dimensions: object.dimensions,
                  category: String(describing: object.category))
    }
}
