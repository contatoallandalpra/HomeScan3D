/// Fila que guarda só a versão mais nova de cada item.
/// Itens inéditos passam na frente; os demais saem por ordem de chegada,
/// então nenhum fica esperando para sempre.
struct LatestQueue<ID: Hashable, Item> {
    private var items: [ID: Item] = [:]
    private var fresh: [ID] = []
    private var updates: [ID] = []

    var isEmpty: Bool { items.isEmpty }

    mutating func push(_ id: ID, _ item: Item, isNew: Bool) {
        if items.updateValue(item, forKey: id) == nil {
            if isNew { fresh.append(id) } else { updates.append(id) }
        }
    }

    mutating func pop() -> (id: ID, item: Item)? {
        while !fresh.isEmpty || !updates.isEmpty {
            let id = fresh.isEmpty ? updates.removeFirst() : fresh.removeFirst()
            if let item = items.removeValue(forKey: id) { return (id, item) }
        }
        return nil
    }

    mutating func remove(_ id: ID) {
        guard items.removeValue(forKey: id) != nil else { return }
        fresh.removeAll { $0 == id }
        updates.removeAll { $0 == id }
    }
}
