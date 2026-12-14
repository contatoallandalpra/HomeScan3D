import RoomPlan

/// Junta vários cômodos da mesma sessão numa estrutura única (iOS 17+).
enum HouseBuilder {
    static func build(from rooms: [CapturedRoom]) async throws -> CapturedStructure {
        let builder = StructureBuilder(options: [.beautifyObjects])
        return try await builder.capturedStructure(from: rooms)
    }
}
