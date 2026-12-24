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
        "box": ("Caixa", "Caixas", "shippingbox.fill"),
    ]

    /// Categorias que podem ser adicionadas à mão, na ordem do menu.
    static let addable = ["bed", "sofa", "table", "chair", "storage", "television", "refrigerator",
                          "stove", "sink", "toilet", "bathtub", "washerDryer", "dishwasher", "oven", "stairs"]

    /// Tamanho padrão (largura, profundidade, altura) em metros.
    static func defaultSize(_ category: String) -> (width: Double, depth: Double, height: Double) {
        switch category {
        case "bed": return (1.4, 1.9, 0.5)
        case "sofa": return (2.0, 0.9, 0.8)
        case "table": return (1.2, 0.8, 0.75)
        case "chair": return (0.45, 0.45, 0.9)
        case "storage": return (1.0, 0.55, 2.0)
        case "television": return (1.2, 0.12, 0.7)
        case "refrigerator": return (0.7, 0.7, 1.8)
        case "stove", "oven", "dishwasher", "washerDryer": return (0.6, 0.6, 0.9)
        case "sink": return (0.6, 0.45, 0.85)
        case "toilet": return (0.4, 0.65, 0.75)
        case "bathtub": return (1.6, 0.75, 0.55)
        case "stairs": return (0.9, 2.8, 2.6)
        default: return (0.6, 0.6, 0.8)
        }
    }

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
