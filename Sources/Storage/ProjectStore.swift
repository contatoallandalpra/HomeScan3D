import Foundation
import RoomPlan

/// Guarda os cômodos em Documents/rooms.json.
/// A pasta Documents fica visível no app Arquivos (No meu iPhone › HomeScan3D),
/// então o JSON também serve de backup.
final class ProjectStore: ObservableObject {
    @Published private(set) var rooms: [ScannedRoom] = []

    private let fileURL: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        fileURL = docs.appendingPathComponent("rooms.json")
        load()
    }

    var sessionGroups: [SessionGroup] {
        Dictionary(grouping: rooms, by: { $0.sessionID })
            .map { SessionGroup(id: $0.key, rooms: $0.value.sorted { $0.date < $1.date }) }
            .sorted { $0.date > $1.date }
    }

    func add(_ room: CapturedRoom, name: String, sessionID: UUID) {
        rooms.append(ScannedRoom(id: UUID(), name: name, date: Date(), sessionID: sessionID, room: room))
        save()
    }

    func delete(ids: [UUID]) {
        rooms.removeAll { ids.contains($0.id) }
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        do {
            rooms = try JSONDecoder().decode([ScannedRoom].self, from: data)
        } catch {
            print("Falha ao ler rooms.json: \(error)")
        }
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(rooms)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            print("Falha ao salvar rooms.json: \(error)")
        }
    }
}
