import SwiftUI
import QuickLook
import RoomPlan

struct HomeView: View {
    @EnvironmentObject private var store: ProjectStore

    @State private var session = ScanSession()
    @State private var showingScanner = false
    @State private var previewURL: URL?
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("HomeScan3D")
                .toolbar { toolbar }
                .overlay {
                    if busy {
                        ProgressView("Montando…")
                            .padding()
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
        }
        .fullScreenCover(isPresented: $showingScanner) {
            ScanScreen(session: session)
                .environmentObject(store)
        }
        .quickLookPreview($previewURL)
        .alert(
            message ?? "",
            isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })
        ) {
            Button("OK", role: .cancel) {}
        }
    }

    // MARK: - Conteúdo

    @ViewBuilder
    private var content: some View {
        if !RoomCaptureSession.isSupported {
            ContentUnavailableView(
                "Aparelho sem LiDAR",
                systemImage: "exclamationmark.triangle",
                description: Text("O RoomPlan precisa de um iPhone ou iPad Pro com LiDAR.")
            )
        } else if store.rooms.isEmpty {
            ContentUnavailableView(
                "Nenhum cômodo ainda",
                systemImage: "cube.transparent",
                description: Text("Toque na câmera para escanear o primeiro cômodo. Escaneie a casa toda sem fechar o app para poder juntar os cômodos depois.")
            )
        } else {
            roomList
        }
    }

    private var roomList: some View {
        List {
            ForEach(store.sessionGroups) { group in
                Section {
                    ForEach(group.rooms) { item in
                        Button { preview(item) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).font(.body)
                                Text(summary(item.room)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .contextMenu {
                            Button { exportOBJ(item) } label: { Label("Exportar OBJ", systemImage: "square.and.arrow.down") }
                            Button(role: .destructive) { store.delete(ids: [item.id]) } label: { Label("Apagar", systemImage: "trash") }
                        }
                    }
                    .onDelete { offsets in
                        store.delete(ids: offsets.map { group.rooms[$0].id })
                    }

                    if group.rooms.count >= 2 {
                        Button { buildHouse(group) } label: {
                            Label("Montar casa com \(group.rooms.count) cômodos", systemImage: "house.fill")
                        }
                        .disabled(busy)
                    }
                } header: {
                    Text(header(for: group))
                } footer: {
                    if group.id == session.id {
                        Text("Sessão atual: os próximos cômodos escaneados entram aqui e podem ser juntados.")
                    }
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button { showingScanner = true } label: {
                Label("Escanear", systemImage: "camera.viewfinder")
            }
            .disabled(!RoomCaptureSession.isSupported)
        }
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Button { session = ScanSession() } label: {
                    Label("Nova sessão de scan", systemImage: "arrow.clockwise")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
    }

    // MARK: - Ações

    private func preview(_ item: ScannedRoom) {
        do {
            previewURL = try Exporter.usdz(room: item.room, name: item.name)
        } catch {
            message = "Erro ao exportar: \(error.localizedDescription)"
        }
    }

    private func exportOBJ(_ item: ScannedRoom) {
        do {
            let usdz = try Exporter.usdz(room: item.room, name: item.name)
            _ = try Exporter.obj(from: usdz)
            message = "OBJ salvo em Arquivos › No meu iPhone › HomeScan3D › Exports"
        } catch {
            message = "Erro ao exportar OBJ: \(error.localizedDescription)"
        }
    }

    private func buildHouse(_ group: SessionGroup) {
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let structure = try await HouseBuilder.build(from: group.rooms.map(\.room))
                let name = "Casa " + group.date.formatted(.dateTime.day().month().hour().minute())
                previewURL = try Exporter.usdz(structure: structure, name: name)
            } catch {
                message = "Não foi possível montar a casa: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Textos

    private func header(for group: SessionGroup) -> String {
        let date = group.date.formatted(date: .abbreviated, time: .shortened)
        return group.id == session.id ? "Sessão atual · \(date)" : "Sessão de \(date)"
    }

    private func summary(_ room: CapturedRoom) -> String {
        "\(room.walls.count) paredes · \(room.doors.count) portas · \(room.windows.count) janelas · \(room.objects.count) móveis"
    }
}
