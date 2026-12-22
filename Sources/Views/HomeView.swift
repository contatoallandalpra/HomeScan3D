import SwiftUI
import RoomPlan

struct HomeView: View {
    @EnvironmentObject private var store: ProjectStore
    @State private var session = ScanSession()
    @State private var showingScanner = false
    @State private var showingNewPlan = false
    @State private var openProject: ManualProject?
    @State private var search = ""
    @State private var deletion: Deletion?
    @State private var showHelp = false

    private struct Deletion: Identifiable {
        let id: UUID
        let name: String
        let manual: Bool
    }

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func matches(_ text: String) -> Bool {
        query.isEmpty || text.localizedStandardContains(query)
    }

    var body: some View {
        NavigationStack {
            library
                .navigationTitle("Projetos")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { showHelp = true } label: {
                            Label("Dicas de captura", systemImage: "questionmark.circle")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showingNewPlan = true } label: {
                            Label("Desenhar planta", systemImage: "pencil.and.ruler")
                        }.labelStyle(.titleAndIcon)
                    }
                }
                .navigationDestination(item: $openProject) { project in
                    ScanResultView(subject: .manual(project))
                }
                .sheet(isPresented: $showingNewPlan) {
                    NewPlanSheet { name, plan in
                        openProject = store.createManualProject(name: name, plan: plan)
                    }
                }
                .sheet(isPresented: $showHelp) { help }
                .alert("Apagar projeto?", isPresented: Binding(
                    get: { deletion != nil }, set: { if !$0 { deletion = nil } }
                ), presenting: deletion) { item in
                    Button("Cancelar", role: .cancel) {}
                    Button("Apagar", role: .destructive) {
                        if item.manual { store.deleteManualProject(item.id) }
                        else { store.delete(ids: [item.id]) }
                    }
                } message: { item in
                    Text("“\(item.name)” e suas edições serão removidos deste iPhone.")
                }
        }
        .fullScreenCover(isPresented: $showingScanner, onDismiss: {
            session.end()
            session = ScanSession()
        }) {
            ScanScreen(session: session).environmentObject(store)
        }
    }

    private var library: some View {
        let groups = store.sessionGroups.filter { group in
            matches(store.houseName(for: group.id) ?? "") || group.rooms.contains { matches($0.name) }
        }
        let manual = store.manualProjects.filter { matches($0.name) }

        return List {
            if query.isEmpty {
                Section {
                    if RoomCaptureSession.isSupported {
                        Button { showingScanner = true } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "viewfinder")
                                    .font(.system(size: 34, weight: .light))
                                    .overlay { Image(systemName: "cube").font(.subheadline) }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Escanear cômodo").font(.headline)
                                    Text("Captura 3D com LiDAR").font(.subheadline).opacity(0.86)
                                }
                                Spacer()
                                Image(systemName: "arrow.up.right").font(.headline)
                            }
                            .foregroundStyle(.white)
                            .padding(20)
                            .background(LinearGradient(colors: [.hsAction, Color(red: 0.07, green: 0.23, blue: 0.56)],
                                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                                        in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        }.buttonStyle(.plain)
                    } else {
                        Label("Este aparelho não tem suporte ao scanner LiDAR. Você ainda pode desenhar plantas.", systemImage: "info.circle")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }

            ForEach(groups) { group in
                let house = store.houseName(for: group.id)
                let all = query.isEmpty || matches(house ?? "")
                Section {
                    if group.rooms.count >= 2 {
                        NavigationLink {
                            ScanResultView(subject: .house(group))
                        } label: {
                            Label(house ?? "Montar casa", systemImage: "house.fill")
                                .font(.headline).foregroundStyle(Color.hsAccent)
                            Spacer()
                            Text("\(group.rooms.count) cômodos").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                    ForEach(group.rooms.filter { all || matches($0.name) }) { item in
                        NavigationLink {
                            ScanResultView(subject: .room(item))
                        } label: {
                            ProjectRow(name: item.name, id: item.id, room: item.room)
                        }
                        .projectActions { deletion = Deletion(id: item.id, name: item.name, manual: false) }
                    }
                } header: {
                    Text(group.date.formatted(date: .abbreviated, time: .shortened))
                        .textCase(nil).font(.subheadline.weight(.medium))
                }
                .listRowBackground(Color.hsSurface)
            }

            if !manual.isEmpty {
                Section("Plantas desenhadas") {
                    ForEach(manual) { project in
                        NavigationLink {
                            ScanResultView(subject: .manual(project))
                        } label: {
                            ProjectRow(name: project.name, id: project.id, room: nil)
                        }
                        .projectActions { deletion = Deletion(id: project.id, name: project.name, manual: true) }
                    }
                }
                .listRowBackground(Color.hsSurface)
            }
            if query.isEmpty {
                Section {
                    NavigationLink {
                        ScanResultView(subject: .sample)
                    } label: {
                        Label("Apartamento de exemplo", systemImage: "building.2")
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    if store.rooms.isEmpty && manual.isEmpty {
                        Text("Explore o exemplo ou crie o primeiro projeto. Seus cômodos e plantas ficam neste iPhone.")
                    }
                }
                .listRowBackground(Color.hsSurface)
            } else if groups.isEmpty && manual.isEmpty {
                ContentUnavailableView.search(text: query).listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.hsCanvas.ignoresSafeArea())
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .automatic),
                    prompt: "Buscar cômodo, casa ou planta")
    }

    private var help: some View {
        NavigationStack {
            List {
                Section("Durante a captura") {
                    Label("Mova o iPhone devagar e enquadre os cantos, as portas e o encontro das paredes com o piso.", systemImage: "viewfinder")
                    Label("O azul indica onde o LiDAR ainda não reconstruiu uma superfície. Tente outro ângulo em vidros ou reflexos.", systemImage: "square.fill")
                    Label("Toque em Concluir para conferir a planta e o 3D antes de salvar.", systemImage: "checkmark.circle")
                }
                Section("Como juntar cômodos") {
                    Text("Depois de salvar, atravesse a porta sem sair da câmera. Toque em Próximo cômodo. A opção Montar casa reúne capturas da mesma sessão.")
                }
                Section("Visualização") {
                    Text("Use dois dedos para ampliar e toque duas vezes para recentralizar. Toque no nome do projeto para renomeá-lo.")
                }
                Section { Text("HomeScan3D · " + Self.versionText).foregroundStyle(.secondary).font(.footnote) }
            }
            .navigationTitle("Como usar").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Fechar") { showHelp = false } }
        }
        .presentationDetents([.medium, .large])
    }

    private static let versionText: String = {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        let date = (info["HSBuildDate"] as? String) ?? ""
        var text = "Versão \(version) (build \(build))"
        if !date.isEmpty { text += " · " + date }
        return text
    }()
}

private struct ProjectRow: View {
    @EnvironmentObject private var store: ProjectStore
    let name: String
    let id: UUID
    let room: CapturedRoom?
    @State private var plan: FloorPlan?

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(Color.hsCanvas)
                if let plan, !plan.walls.isEmpty {
                    Canvas { context, size in
                        let transform = PlanTransform(bounds: plan.bounds, size: size, padding: 8)
                        var path = Path()
                        for wall in plan.walls {
                            path.move(to: transform.toView(wall.a))
                            path.addLine(to: transform.toView(wall.b))
                        }
                        context.stroke(path, with: .color(.hsAccent),
                                       style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    }
                } else {
                    Image(systemName: "pencil.and.ruler").foregroundStyle(Color.hsAccent)
                }
            }
            .frame(width: 58, height: 58)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(name).font(.body.weight(.medium)).lineLimit(2)
                if let plan, !plan.walls.isEmpty {
                    Text(PlanFormat.summary(plan.measurements))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(2)
                } else if room == nil {
                    Text("Planta em branco").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
        .onAppear {
            if let drawn = store.drawnPlan(for: id) {
                plan = FloorPlan(geometry: drawn.geometry(), align: false)
            } else if let room {
                plan = FloorPlan(room: room)
            }
        }
    }
}

private extension View {
    func projectActions(delete: @escaping () -> Void) -> some View {
        self.swipeActions(allowsFullSwipe: false) {
            Button(role: .destructive, action: delete) { Label("Apagar", systemImage: "trash") }
        }
        .contextMenu {
            Button(role: .destructive, action: delete) { Label("Apagar", systemImage: "trash") }
        }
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
