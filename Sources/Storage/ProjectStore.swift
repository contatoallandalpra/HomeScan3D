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
    @Published private(set) var meta = StoreMeta()

    private var summaries: [UUID: String] = [:]
    private let fileURL: URL
    private let metaURL: URL
    private let ioQueue = DispatchQueue(label: "HomeScan3D.store", qos: .utility)

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        fileURL = docs.appendingPathComponent("rooms.json")
        metaURL = docs.appendingPathComponent("meta.json")
        load()
        if let data = try? Data(contentsOf: metaURL), let decoded = try? JSONDecoder().decode(StoreMeta.self, from: data) {
            meta = decoded
        }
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
        for id in ids {
            meta.edits[id] = nil
            meta.drawn?[id] = nil
        }
        save()
        saveMeta()
    }

    func rename(roomID: UUID, to name: String) {
        guard let i = rooms.firstIndex(where: { $0.id == roomID }) else { return }
        rooms[i].name = name
        summaries[roomID] = nil
        save()
    }

    func houseName(for sessionID: UUID) -> String? { meta.houseNames[sessionID] }

    func setHouseName(_ name: String, for sessionID: UUID) {
        meta.houseNames[sessionID] = name
        saveMeta()
    }

    /// Ajustes da planta de um cômodo (id do cômodo) ou da casa (id da sessão).
    func edits(for id: UUID) -> PlanEdits { meta.edits[id] ?? PlanEdits() }

    func setEdits(_ edits: PlanEdits, for id: UUID) {
        meta.edits[id] = edits.isEmpty ? nil : edits
        saveMeta()
    }

    // MARK: - Plantas desenhadas

    var manualProjects: [ManualProject] {
        (meta.manualProjects ?? []).sorted { $0.date > $1.date }
    }

    func drawnPlan(for id: UUID) -> DrawnPlan? { meta.drawn?[id] }

    func setDrawnPlan(_ plan: DrawnPlan?, for id: UUID) {
        var all = meta.drawn ?? [:]
        all[id] = plan
        meta.drawn = all
        saveMeta()
    }

    @discardableResult
    func createManualProject(name: String, plan: DrawnPlan) -> ManualProject {
        let project = ManualProject(id: UUID(), name: name, date: Date())
        meta.manualProjects = (meta.manualProjects ?? []) + [project]
        var all = meta.drawn ?? [:]
        all[project.id] = plan
        meta.drawn = all
        var originals = meta.originals ?? [:]
        originals[project.id] = plan
        meta.originals = originals
        saveMeta()
        return project
    }

    func originalPlan(for id: UUID) -> DrawnPlan? { meta.originals?[id] }

    func renameManualProject(_ id: UUID, to name: String) {
        guard var list = meta.manualProjects, let i = list.firstIndex(where: { $0.id == id }) else { return }
        list[i].name = name
        meta.manualProjects = list
        saveMeta()
    }

    func deleteManualProject(_ id: UUID) {
        meta.manualProjects?.removeAll { $0.id == id }
        meta.drawn?[id] = nil
        meta.originals?[id] = nil
        meta.edits[id] = nil
        saveMeta()
    }

    private func saveMeta() {
        let snapshot = meta
        let url = metaURL
        ioQueue.async {
            do {
                try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
            } catch {
                print("Falha ao salvar meta.json: \(error)")
            }
        }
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

/// Nomes das casas montadas e ajustes manuais das plantas (Documents/meta.json).
struct StoreMeta: Codable {
    var houseNames: [UUID: String] = [:]
    var edits: [UUID: PlanEdits] = [:]
    /// Plantas desenhadas: criadas do zero (id do projeto) ou scans com paredes editadas.
    var drawn: [UUID: DrawnPlan]? = nil
    var manualProjects: [ManualProject]? = nil
    /// Planta como foi criada, para "Restaurar original".
    var originals: [UUID: DrawnPlan]? = nil
}

/// Planta criada do zero no app.
struct ManualProject: Codable, Identifiable, Hashable {
    let id: UUID
    var name: String
    let date: Date
}
