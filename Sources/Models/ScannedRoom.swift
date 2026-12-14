import Foundation
import RoomPlan

/// Um cômodo escaneado e salvo.
/// `sessionID` identifica a sessão AR em que ele foi capturado:
/// só cômodos da mesma sessão compartilham o mesmo sistema de coordenadas
/// e podem ser juntados numa casa.
struct ScannedRoom: Identifiable, Codable {
    let id: UUID
    var name: String
    let date: Date
    let sessionID: UUID
    let room: CapturedRoom
}

/// Agrupamento de cômodos por sessão de scan.
struct SessionGroup: Identifiable {
    let id: UUID
    let rooms: [ScannedRoom]

    var date: Date { rooms.map(\.date).min() ?? Date() }
}
