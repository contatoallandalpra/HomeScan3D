import Foundation
import RoomPlan

/// Guarda os cômodos em Documents/rooms.json.
/// A pasta Documents fica visível no app Arquivos (No meu iPhone › HomeScan3D),
/// então o JSON também serve de backup.
/// A gravação roda fora da thread principal para não travar a interface.
@MainActor
final class ProjectStore: ObservableObject {
    @Published private(set) var rooms: [ScannedRoom] = [] {
        didSet { rebuildCaches() }
    }
    @Published private(set) var sessionGroups: [SessionGroup] = []

    private var summaries: [UUID: String] = [:]
    private let fileURL: URL
    private let ioQueue = DispatchQueue(label: "HomeScan3D.store", qos: .utility)

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        fileURL = docs.appendingPathComponent("rooms.json")
        load()
        rebuildCaches()
    }

    func summary(for item: ScannedRoom) -> String {
        if let cached = summaries[item.id] { return cached }
        let text = PlanFormat.summary(FloorPlan(room: item.room).measurements)
        summaries[item.id] = text
        return text
    }

    func add(_ room: CapturedRoom, name: String, sessionID: UUID) {
        rooms.append(ScannedRoom(id: UUID(), name: name, date: Date(), sessionID: sessionID, room: room))
        save()
    }

    func delete(ids: [UUID]) {
        rooms.removeAll { ids.contains($0.id) }
        save()
    }

    private func rebuildCaches() {
        sessionGroups = Dictionary(grouping: rooms, by: { $0.sessionID })
            .map { SessionGroup(id: $0.key, rooms: $0.value.sorted { $0.date < $1.date }) }
            .sorted { $0.date > $1.date }
        let ids = Set(rooms.map(\.id))
        summaries = summaries.filter { ids.contains($0.key) }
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
        let snapshot = rooms
        let url = fileURL
        ioQueue.async {
            do {
                let data = try JSONEncoder().encode(snapshot)
                try data.write(to: url, options: .atomic)
            } catch {
                print("Falha ao salvar rooms.json: \(error)")
            }
        }
    }
}
