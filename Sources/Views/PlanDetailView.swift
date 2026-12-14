import SwiftUI
import QuickLook
import RoomPlan

/// Planta baixa com medidas de um cômodo ou da casa montada,
/// com atalhos para ver em 3D/AR e exportar.
struct PlanDetailView: View {
    enum Subject {
        case room(ScannedRoom)
        case house(SessionGroup)
    }

    let subject: Subject

    @State private var plan: FloorPlan?
    @State private var structure: CapturedStructure?
    @State private var showObjects = true
    @State private var previewURL: URL?
    @State private var busy: String?
    @State private var message: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let plan {
                    planCard(plan)
                    measurements(plan.measurements)
                    actions(plan)
                } else if busy == nil {
                    ContentUnavailableView("Sem planta", systemImage: "square.dashed",
                                           description: Text(message ?? "Não foi possível gerar a planta."))
                }
            }
            .padding()
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if let busy {
                ProgressView(busy)
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .task { await load() }
        .quickLookPreview($previewURL)
        .alert(
            message ?? "",
            isPresented: Binding(get: { message != nil && plan != nil }, set: { if !$0 { message = nil } })
        ) {
            Button("OK", role: .cancel) {}
        }
    }

    // MARK: - Partes

    private func planCard(_ plan: FloorPlan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            FloorPlanView(plan: plan, showObjects: showObjects)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.gray.opacity(0.3)))
            Toggle("Mostrar móveis", isOn: $showObjects)
                .font(.subheadline)
        }
    }

    private func measurements(_ m: PlanMeasurements) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Medidas").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                ForEach(Array(PlanFormat.lines(m).enumerated()), id: \.offset) { _, row in
                    GridRow {
                        Text(row.0).foregroundStyle(.secondary)
                        Text(row.1).monospacedDigit()
                    }
                }
            }
            if !m.wallLengths.isEmpty {
                DisclosureGroup("Comprimento de cada parede") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(m.wallLengths.enumerated()), id: \.offset) { index, length in
                            HStack {
                                Text("Parede \(index + 1)").foregroundStyle(.secondary)
                                Spacer()
                                Text(PlanFormat.meters(length)).monospacedDigit()
                            }
                        }
                    }
                    .padding(.top, 4)
                }
            }
            Text("Medidas aproximadas do LiDAR (margem de alguns centímetros).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func actions(_ plan: FloorPlan) -> some View {
        VStack(spacing: 10) {
            Button { Task { await show3D() } } label: {
                Label("Ver em 3D / AR", systemImage: "cube")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)

            Button { exportPlan(plan) } label: {
                Label("Exportar planta (PDF e PNG)", systemImage: "doc.richtext")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            if case .room = subject {
                Button { Task { await exportOBJ() } } label: {
                    Label("Exportar OBJ", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .disabled(busy != nil)
    }

    // MARK: - Ações

    private var title: String {
        switch subject {
        case .room(let item): return item.name
        case .house(let group): return "Casa · \(group.rooms.count) cômodos"
        }
    }

    private var fileName: String {
        switch subject {
        case .room(let item): return item.name
        case .house(let group): return "Casa " + group.date.formatted(.dateTime.day().month().hour().minute())
        }
    }

    @MainActor
    private func load() async {
        guard plan == nil else { return }
        switch subject {
        case .room(let item):
            plan = FloorPlan(room: item.room)
        case .house(let group):
            busy = "Montando a casa…"
            defer { busy = nil }
            do {
                let built = try await HouseBuilder.build(from: group.rooms.map(\.room))
                structure = built
                plan = FloorPlan(structure: built)
            } catch {
                message = "Não foi possível montar a casa: \(error.localizedDescription)"
            }
        }
    }

    @MainActor
    private func show3D() async {
        busy = "Preparando 3D…"
        defer { busy = nil }
        do {
            switch subject {
            case .room(let item):
                let room = item.room, id = item.id
                previewURL = try await Task.detached(priority: .userInitiated) {
                    try Exporter.previewUSDZ(room: room, id: id)
                }.value
            case .house:
                guard let structure else { return }
                let name = fileName
                previewURL = try await Task.detached(priority: .userInitiated) {
                    try Exporter.usdz(structure: structure, name: name)
                }.value
            }
        } catch {
            message = "Erro ao exportar: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func exportOBJ() async {
        guard case .room(let item) = subject else { return }
        busy = "Exportando OBJ…"
        defer { busy = nil }
        let room = item.room, name = item.name
        do {
            try await Task.detached(priority: .userInitiated) {
                let usdz = try Exporter.usdz(room: room, name: name)
                _ = try Exporter.obj(from: usdz)
            }.value
            message = "OBJ salvo em Arquivos › No meu iPhone › HomeScan3D › Exports"
        } catch {
            message = "Erro ao exportar OBJ: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func exportPlan(_ plan: FloorPlan) {
        do {
            previewURL = try Exporter.floorPlan(plan, title: title, name: fileName)
        } catch {
            message = "Erro ao exportar a planta: \(error.localizedDescription)"
        }
    }
}
