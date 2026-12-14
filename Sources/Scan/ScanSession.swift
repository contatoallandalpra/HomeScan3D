import ARKit

/// Uma sessão AR reaproveitada entre cômodos.
/// Enquanto a mesma ARSession continua rodando, todos os cômodos ficam
/// no mesmo sistema de coordenadas e o StructureBuilder consegue alinhá-los.
final class ScanSession {
    let id = UUID()
    let arSession = ARSession()
}
