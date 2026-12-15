import SwiftUI
import RoomPlan

struct HomeView: View {
    @EnvironmentObject private var store: ProjectStore

    @State private var session = ScanSession()
    @State private var showingScanner = false
    @State private var showingNewPlan = false
    @State private var openProject: ManualProject?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("HomeScan3D")
                .toolbar { toolbar }
                .navigationDestination(item: $openProject) { project in
                    ScanResultView(subject: .manual(project))
                }
                .sheet(isPresented: $showingNewPlan) {
                    NewPlanSheet { name, plan in
                        openProject = store.createManualProject(name: name, plan: plan)
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    Text(Self.versionText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
        }
        .fullScreenCover(isPresented: $showingScanner, onDismiss: {
            // Desliga a câmera/LiDAR ao sair do scanner. Os próximos cômodos
            // entram numa sessão nova, porque o alinhamento foi perdido.
            session.end()
            session = ScanSession()
        }) {
            ScanScreen(session: session)
                .environmentObject(store)
        }
    }

    // MARK: - Conteúdo

    @ViewBuilder
    private var content: some View {
        let nothingSaved = store.rooms.isEmpty && store.manualProjects.isEmpty
        if !RoomCaptureSession.isSupported && nothingSaved {
            ContentUnavailableView {
                Label("Aparelho sem LiDAR", systemImage: "exclamationmark.triangle")
            } description: {
                Text("O RoomPlan precisa de um iPhone ou iPad Pro com LiDAR.")
            } actions: {
                sampleLink
                Button { showingNewPlan = true } label: {
                    Label("Desenhar uma planta", systemImage: "pencil.and.ruler")
                }
                .buttonStyle(.bordered)
            }
        } else if nothingSaved {
            ContentUnavailableView {
                Label("Nenhum cômodo ainda", systemImage: "cube.transparent")
            } description: {
                Text("Toque na câmera para escanear. Para juntar os cômodos numa casa, escaneie todos em sequência sem sair do scanner, usando \"Próximo cômodo\".")
            } actions: {
                sampleLink
                Button { showingNewPlan = true } label: {
                    Label("Desenhar uma planta", systemImage: "pencil.and.ruler")
                }
                .buttonStyle(.bordered)
            }
        } else {
            roomList
        }
    }

    private var sampleLink: some View {
        NavigationLink {
            ScanResultView(subject: .sample)
        } label: {
            Label("Ver apartamento de exemplo", systemImage: "building.2")
        }
        .buttonStyle(.borderedProminent)
    }

    private var roomList: some View {
        List {
            ForEach(store.sessionGroups) { group in
                Section {
                    ForEach(group.rooms) { item in
                        NavigationLink {
                            ScanResultView(subject: .room(item))
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).font(.body)
                                Text(store.summary(for: item)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .contextMenu {
                            Button(role: .destructive) { store.delete(ids: [item.id]) } label: { Label("Apagar", systemImage: "trash") }
                        }
                    }
                    .onDelete { offsets in
                        store.delete(ids: offsets.map { group.rooms[$0].id })
                    }

                    if group.rooms.count >= 2 {
                        NavigationLink {
                            ScanResultView(subject: .house(group))
                        } label: {
                            Label(store.houseName(for: group.id) ?? "Montar casa com \(group.rooms.count) cômodos",
                                  systemImage: "house.fill")
                        }
                    }
                } header: {
                    Text(header(for: group))
                }
            }

            if !store.manualProjects.isEmpty {
                Section("Plantas desenhadas") {
                    ForEach(store.manualProjects) { project in
                        NavigationLink {
                            ScanResultView(subject: .manual(project))
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(project.name).font(.body)
                                Text(manualSummary(project)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .contextMenu {
                            Button(role: .destructive) { store.deleteManualProject(project.id) } label: { Label("Apagar", systemImage: "trash") }
                        }
                    }
                    .onDelete { offsets in
                        let list = store.manualProjects
                        for i in offsets { store.deleteManualProject(list[i].id) }
                    }
                }
            }

            Section {
                NavigationLink {
                    ScanResultView(subject: .sample)
                } label: {
                    Label("Apartamento de exemplo", systemImage: "building.2")
                }
            } footer: {
                Text("Mostra o 3D, a planta e as exportações com um apartamento pronto.")
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { showingNewPlan = true } label: {
                Label("Desenhar planta", systemImage: "pencil.and.ruler")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button { showingScanner = true } label: {
                Label("Escanear", systemImage: "camera.viewfinder")
            }
            .disabled(!RoomCaptureSession.isSupported)
        }
    }

    // MARK: - Textos

    /// "Versão 1.0 (build 12) · 14/12/2026 00:50", lido do Info.plist gerado no build.
    private static let versionText: String = {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        let date = (info["HSBuildDate"] as? String) ?? ""
        var text = "Versão \(version) (build \(build))"
        if !date.isEmpty { text += " · " + date }
        return text
    }()

    private func manualSummary(_ project: ManualProject) -> String {
        guard let drawn = store.drawnPlan(for: project.id), !drawn.walls.isEmpty else { return "Planta em branco" }
        return PlanFormat.summary(FloorPlan(geometry: drawn.geometry(), align: false).measurements)
    }

    private func header(for group: SessionGroup) -> String {
        "Sessão de " + group.date.formatted(date: .abbreviated, time: .shortened)
    }
}

/// Criar planta do zero: em branco ou um retângulo com as medidas digitadas.
struct NewPlanSheet: View {
    let onCreate: (String, DrawnPlan) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var startWithRoom = true
    @State private var width = 4.0
    @State private var depth = 3.0
    @State private var height = 2.6

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Nome (ex.: Quarto, Apartamento)", text: $name)
                }
                Section {
                    Toggle("Começar com um cômodo retangular", isOn: $startWithRoom)
                    if startWithRoom {
                        MeterField(title: "Largura", value: $width)
                        MeterField(title: "Profundidade", value: $depth)
                        MeterField(title: "Pé-direito", value: $height)
                    }
                } footer: {
                    Text(startWithRoom
                         ? "Depois você ajusta paredes, medidas, portas, janelas e móveis na planta."
                         : "A planta abre em branco no modo de desenho: arraste para criar cada parede.")
                }
            }
            .navigationTitle("Nova planta")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Criar") {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let plan = startWithRoom
                            ? DrawnPlan.rectangle(width: max(width, 0.5), depth: max(depth, 0.5), height: min(max(height, 1), 10))
                            : DrawnPlan()
                        dismiss()
                        onCreate(trimmed.isEmpty ? "Planta nova" : trimmed, plan)
                    }
                }
            }
        }
    }
}
