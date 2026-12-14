import Foundation

/// Nomes em português e ícones (SF Symbols) das categorias de móveis do RoomPlan.
enum PlanCatalog {
    private static let entries: [String: (singular: String, plural: String, icon: String)] = [
        "storage": ("Armário", "Armários", "cabinet.fill"),
        "refrigerator": ("Geladeira", "Geladeiras", "refrigerator.fill"),
        "stove": ("Fogão", "Fogões", "stove.fill"),
        "bed": ("Cama", "Camas", "bed.double.fill"),
        "sink": ("Pia", "Pias", "sink.fill"),
        "washerDryer": ("Lavadora", "Lavadoras", "washer.fill"),
        "toilet": ("Vaso sanitário", "Vasos sanitários", "toilet.fill"),
        "bathtub": ("Banheira", "Banheiras", "bathtub.fill"),
        "oven": ("Forno", "Fornos", "oven.fill"),
        "dishwasher": ("Lava-louças", "Lava-louças", "dishwasher.fill"),
        "table": ("Mesa", "Mesas", "table.furniture.fill"),
        "sofa": ("Sofá", "Sofás", "sofa.fill"),
        "chair": ("Cadeira", "Cadeiras", "chair.fill"),
        "fireplace": ("Lareira", "Lareiras", "fireplace.fill"),
        "television": ("TV", "TVs", "tv.fill"),
        "stairs": ("Escada", "Escadas", "stairs"),
    ]

    static func name(_ category: String) -> String {
        entries[category]?.singular ?? category
    }

    static func name(_ category: String, count: Int) -> String {
        guard let e = entries[category] else { return category }
        return count == 1 ? e.singular : e.plural
    }

    static func icon(_ category: String) -> String {
        entries[category]?.icon ?? "cube.fill"
    }

    /// Categorias com a contagem, da mais comum para a menos comum.
    static func counts(_ objects: [PlanBox]) -> [(category: String, count: Int)] {
        Dictionary(grouping: objects, by: \.category)
            .map { (category: $0.key, count: $0.value.count) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : name($0.category) < name($1.category) }
    }
}
