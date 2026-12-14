import CoreGraphics
import Foundation

/// Ajustes feitos à mão na planta: móveis removidos, movidos ou girados.
/// Os índices são a posição do móvel na lista do scan, que nunca muda.
/// Deslocamentos ficam em metros, no sistema da planta (já girada).
struct PlanEdits: Codable, Equatable {
    var removed: Set<Int> = []
    var offsets: [Int: CGPoint] = [:]
    var turns: [Int: Int] = [:]

    var isEmpty: Bool { removed.isEmpty && offsets.isEmpty && turns.values.allSatisfy { $0 % 4 == 0 } }
}
