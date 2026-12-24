import SwiftUI
import QuickLook
import RoomPlan

/// Resultado do scan (ou planta desenhada): 3D interativo e planta 2D, estatísticas,
/// objetos detectados, medidas, edição de móveis e paredes, AR em tamanho real e exportações.
struct ScanResultView: View {
    enum Subject {
        case room(ScannedRoom)
        case house(SessionGroup)
        case manual(ManualProject)
        case sample
    }

    private enum Mode: String, CaseIterable, Identifiable {
        case model3D = "3D", plan = "Planta"
        var id: String { rawValue }
    }

    private enum ExportKind { case usdz, obj, pdf, png }

    /// O que está sendo editado na folha de medidas.
    private enum MeasureTarget: Identifiable {
        case wall(DrawnPlan.Wall)
        case inset(DrawnPlan.Inset, wallLength: Double)

        var id: UUID {
            switch self {
            case .wall(let w): return w.id
            case .inset(let i, _): return i.id
            }
        }
    }

    let subject: Subject

    @EnvironmentObject private var store: ProjectStore
    @EnvironmentObject private var router: AppRouter
    @Environment(\.dismiss) private var dismiss
    @Namespace private var modeSpace

    @State private var mode: Mode = .model3D
    @State private var geometry: ScanGeometry?
    @State private var basePlan: FloorPlan?
    @State private var structure: CapturedStructure?
    @State private var edits = PlanEdits()
    /// Planta editável. Quando existe, substitui a geometria do scan.
    @State private var drawn: DrawnPlan?
    @State private var geometryVersion = 0

    @State private var showFurniture = true
    @State private var showMeasures = false
    @State private var tool: PlanTool = .view
    @State private var selected: Int?
    @State private var wallSelection: WallSelection?
    @State private var fullscreen = false
    @State private var detailsExpanded = false
    @State private var cameraReset = 0

    @State private var showObjects = false
    @State private var showMeasurements = false
    @State private var measureTarget: MeasureTarget?
    @State private var renaming = false
    @State private var draftName = ""
    @State private var sampleName = "Apartamento exemplo"
    @State private var confirmRestore = false

    /// Estado da planta num momento (para desfazer/refazer).
    private struct Snapshot: Equatable {
        var drawn: DrawnPlan?
        var edits: PlanEdits
    }
    @State private var undoStack: [Snapshot] = []
    @State private var redoStack: [Snapshot] = []
    @State private var committed: Snapshot?
    /// Geometria do scan, guardada para voltar ao original sem reprocessar.
    @State private var scanGeometry: ScanGeometry?

    @State private var busy: String?
    @State private var message: String?
    @State private var previewURL: URL?
    @State private var shared: SharedFile?

    private var plan: FloorPlan? { basePlan?.applying(edits) }
    private var editing: Bool { tool != .view }
    private var editingWalls: Bool { tool == .walls || tool == .drawWall }

    var body: some View {
        ZStack {
            Color.hsCanvas.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                viewer
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if !fullscreen {
                    panel
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            if let busy {
                ProgressView(busy)
                    .tint(.white)
                    .padding(20)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .preferredColorScheme(.dark)
        .task {
            await load()
            if committed == nil { committed = Snapshot(drawn: drawn, edits: edits) }
        }
        .onChange(of: drawn) { applyDrawn() }
        .onChange(of: storedPlan) { _, saved in adopt(saved) }
        .sheet(isPresented: $showObjects) {
            DetectedObjectsSheet(counts: PlanCatalog.counts(plan?.objects ?? []))
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showMeasurements) {
            if let plan { MeasurementsSheet(measurements: plan.measurements).presentationDetents([.medium, .large]) }
        }
        .sheet(item: $measureTarget) { target in
            measureSheet(target).presentationDetents([.medium])
        }
        .sheet(item: $shared) { file in
            ShareSheet(items: [file.url]).presentationDetents([.medium, .large])
        }
        .quickLookPreview($previewURL)
        .alert("Renomear", isPresented: $renaming) {
            TextField("Nome", text: $draftName)
            Button("Salvar") { applyRename() }
            Button("Cancelar", role: .cancel) {}
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        }
        .confirmationDialog("Restaurar a planta original?", isPresented: $confirmRestore, titleVisibility: .visible) {
            Button("Restaurar original", role: .destructive) { Task { await restoreOriginal() } }
        } message: {
            Text(isScan
                 ? "Paredes, portas, janelas e móveis voltam a ser os do scan. Dá para desfazer logo depois."
                 : "A planta volta a ser como foi criada. Dá para desfazer logo depois.")
        }
    }

    // MARK: - Cabeçalho

    private var header: some View {
        HStack {
            CircleIconButton(systemName: "chevron.left") { dismiss() }.accessibilityLabel("Voltar")
            Spacer()
            Button {
                draftName = title
                renaming = true
            } label: {
                VStack(spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title).font(.headline).lineLimit(1)
                        Image(systemName: "pencil").font(.caption).foregroundStyle(.secondary)
                    }
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            Spacer()
            CircleIconButton(systemName: fullscreen ? "arrow.down.right.and.arrow.up.left"
                                                    : "arrow.up.left.and.arrow.down.right") {
                withAnimation(.snappy) { fullscreen.toggle() }
            }.accessibilityLabel(fullscreen ? "Sair da tela cheia" : "Tela cheia")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - Visualizador

    @ViewBuilder
    private var viewer: some View {
        ZStack(alignment: .bottom) {
            if let geometry, let basePlan, let plan {
                switch mode {
                case .model3D:
                    ZStack {
                        ModelBackdrop()
                        DollhouseView(geometry: geometry, rotation: basePlan.rotation, edits: edits,
                                      showFurniture: showFurniture, resetToken: cameraReset,
                                      version: geometryVersion)
                    }
                    .onTapGesture(count: 2) { cameraReset += 1 }
                case .plan:
                    InteractivePlanView(plan: plan, edits: $edits, selected: $selected,
                                        drawn: $drawn, wallSelection: $wallSelection, tool: tool,
                                        showFurniture: showFurniture, showMeasures: showMeasures,
                                        onCommit: saveEdits, onDrawnCommit: saveDrawn)
                }
                if !fullscreen || editing { overlayControls }
            } else if busy == nil {
                ContentUnavailableView("Sem modelo", systemImage: "cube.transparent",
                                       description: Text("Não foi possível montar o modelo deste scan."))
            }
        }
    }

    private var overlayControls: some View {
        VStack(spacing: 10) {
            if mode == .plan && editing {
                if editingWalls { wallBar } else { furnitureBar }
                editToolPicker
            }
            HStack(spacing: 8) {
                Button {
                    withAnimation(.snappy) { showFurniture.toggle() }
                    if !showFurniture { selected = nil }
                } label: {
                    Label("Móveis", systemImage: showFurniture ? "sofa.fill" : "sofa")
                        .foregroundStyle(showFurniture ? Color.hsAccent : .secondary)
                        .pillStyle()
                }
                if mode == .plan {
                    Button { withAnimation(.snappy) { showMeasures.toggle() } } label: {
                        Label("Cotas", systemImage: "ruler")
                            .foregroundStyle(showMeasures || editingWalls ? Color.hsAccent : .secondary)
                            .pillStyle()
                    }
                }
                Spacer()
                if mode == .model3D {
                    Button { cameraReset += 1 } label: {
                        Image(systemName: "scope")
                            .frame(width: 44, height: 44)
                            .background(Color.hsSurface, in: Circle())
                    }
                    .accessibilityLabel("Recentralizar modelo")
                } else {
                    Button {
                        withAnimation(.snappy) { setTool(editing ? .view : .furniture) }
                    } label: {
                        Label(editing ? "Concluir" : "Editar planta", systemImage: editing ? "checkmark" : "pencil")
                            .foregroundStyle(.white)
                            .pillStyle(prominent: true)
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    /// Escolha entre editar móveis ou paredes.
    private var editToolPicker: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                toolButton(.furniture, title: "Móveis", icon: "sofa", active: tool == .furniture)
                toolButton(.walls, title: "Paredes", icon: "square.split.2x2", active: editingWalls)
            }
            .padding(3)
            .background(Capsule().fill(Color(white: 0.13).opacity(0.94)))
            Spacer(minLength: 0)
            historyButton("arrow.uturn.backward", enabled: !undoStack.isEmpty) { Task { await undo() } }
            historyButton("arrow.uturn.forward", enabled: !redoStack.isEmpty) { Task { await redo() } }
            Menu {
                Button(role: .destructive) { confirmRestore = true } label: {
                    Label("Restaurar original", systemImage: "arrow.counterclockwise")
                }
                .disabled(!canRestore)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color(white: 0.13).opacity(0.94)))
            }
        }
    }

    private func historyButton(_ icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(enabled ? Color.white : Color.white.opacity(0.3))
                .frame(width: 38, height: 38)
                .background(Circle().fill(Color(white: 0.13).opacity(0.94)))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func toolButton(_ value: PlanTool, title: String, icon: String, active: Bool) -> some View {
        Button { withAnimation(.snappy) { setTool(value) } } label: {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(active ? Color.white : Color.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Capsule().fill(active ? Color.hsAction : Color.clear))
        }
        .buttonStyle(.plain)
    }

    private var furnitureBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(PlanCatalog.addable, id: \.self) { category in
                        Button { addItem(category) } label: {
                            Label(PlanCatalog.name(category), systemImage: PlanCatalog.icon(category))
                        }
                    }
                } label: {
                    Label("Móvel", systemImage: "plus").pillStyle()
                }
                if let selected, showFurniture {
                    Button {
                        edits.turns[selected, default: 0] += 1
                        saveEdits()
                    } label: { Label("Girar", systemImage: "rotate.right").pillStyle() }
                    Button {
                        edits.removed.insert(selected)
                        self.selected = nil
                        saveEdits()
                    } label: { Label("Remover", systemImage: "trash").foregroundStyle(.red).pillStyle() }
                } else {
                    hint("Toque num móvel para selecionar e arraste para mover.")
                }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    private var wallBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.snappy) { setTool(tool == .drawWall ? .walls : .drawWall) }
                } label: {
                    Label(tool == .drawWall ? "Desenhando…" : "Nova parede", systemImage: "pencil.line")
                        .pillStyle(prominent: tool == .drawWall)
                }
                if tool == .drawWall {
                    hint("Arraste de um ponto a outro para criar a parede.")
                } else {
                    switch wallSelection {
                    case .wall(let id)?:
                        if let wall = drawn?.wall(id) {
                            Button { measureTarget = .wall(wall) } label: {
                                Label(PlanFormat.meters(wall.length), systemImage: "ruler").pillStyle()
                            }
                            Button { addInset(.door, to: id) } label: { Label("Porta", systemImage: "door.left.hand.open").pillStyle() }
                            Button { addInset(.window, to: id) } label: { Label("Janela", systemImage: "window.casement").pillStyle() }
                            Button { addInset(.opening, to: id) } label: { Label("Vão", systemImage: "rectangle.portrait.dashed").pillStyle() }
                            Button { addInset(.niche, to: id) } label: { Label("Nicho", systemImage: "rectangle.inset.filled").pillStyle() }
                            Button { addInset(.beam, to: id) } label: { Label("Viga", systemImage: "rectangle.topthird.inset.filled").pillStyle() }
                            Button {
                                drawn?.removeWall(id)
                                wallSelection = nil
                                saveDrawn()
                            } label: { Label("Apagar", systemImage: "trash").foregroundStyle(.red).pillStyle() }
                        }
                    case .inset(let id)?:
                        if let inset = drawn?.insets.first(where: { $0.id == id }) {
                            Button {
                                measureTarget = .inset(inset, wallLength: drawn?.wall(inset.wallID)?.length ?? 10)
                            } label: {
                                Label("\(inset.kind.name) · \(PlanFormat.meters(inset.width))", systemImage: "ruler").pillStyle()
                            }
                            Button {
                                drawn?.insets.removeAll { $0.id == id }
                                wallSelection = nil
                                saveDrawn()
                            } label: { Label("Apagar", systemImage: "trash").foregroundStyle(.red).pillStyle() }
                        }
                    case nil:
                        hint("Arraste os cantos ou as paredes. Toque numa parede para medidas, portas, janelas, nichos e vigas.")
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Capsule().fill(Color(white: 0.13).opacity(0.94)))
    }

    // MARK: - Painel inferior

    private var panel: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                modePicker
                Spacer(minLength: 0)
                Button {
                    // O Quick Look solta o cômodo inteiro, opaco e desalinhado, em cima da câmera.
                    // A aba de AR encaixa a planta nas paredes reais; o Quick Look fica só para o exemplo.
                    if let arProject { router.openInAR(arProject) } else { Task { await openAR() } }
                } label: {
                    Image(systemName: "arkit").frame(width: 44, height: 44)
                        .background(Color.hsSurface, in: Circle())
                }
                .accessibilityLabel("Ver em realidade aumentada")
                .disabled(plan == nil || busy != nil)
                Menu {
                    Section("Planta") {
                        Button { Task { await export(.pdf) } } label: { Label("PDF", systemImage: "doc.richtext") }
                        Button { Task { await export(.png) } } label: { Label("Imagem PNG", systemImage: "photo") }
                    }
                    Section("Modelo 3D") {
                        Button { Task { await export(.usdz) } } label: { Label("USDZ", systemImage: "cube") }
                        Button { Task { await export(.obj) } } label: { Label("OBJ", systemImage: "cube.transparent") }
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
                        .background(Color.hsAction, in: Circle()).foregroundStyle(.white)
                }
                .accessibilityLabel("Exportar")
                .disabled(plan == nil || busy != nil)
            }
            .font(.headline)
            if let plan, !editing {
                Button {
                    withAnimation(.snappy) { detailsExpanded.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "ruler")
                            .foregroundStyle(Color.hsAccent)
                        Text("Detalhes").font(.subheadline.weight(.medium))
                        Spacer()
                        Text(PlanFormat.summary(plan.measurements))
                            .font(.caption.monospacedDigit()).lineLimit(1).foregroundStyle(.secondary)
                        Image(systemName: detailsExpanded ? "chevron.down" : "chevron.up")
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
                if detailsExpanded {
                    ScrollView {
                        VStack(spacing: 10) {
                            StatsRow(items: [
                                (plan.walls.count, "Paredes"), (plan.doors.count, "Portas"),
                                (plan.windows.count, "Janelas"), (plan.objects.count, "Objetos")
                            ])
                            DisclosureCard(title: "Medidas", detail: PlanFormat.summary(plan.measurements)) {
                                showMeasurements = true
                            }
                            DisclosureCard(title: "Objetos", detail: objectsSummary(plan)) { showObjects = true }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: 184)
                }
            }
        }
        .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 6)
        .background(Color.hsCanvas.ignoresSafeArea(edges: .bottom))
    }

    private var modePicker: some View {
        HStack(spacing: 0) {
            ForEach(Mode.allCases) { m in
                Button {
                    withAnimation(.snappy) {
                        mode = m
                        if m == .model3D { setTool(.view) }
                    }
                } label: {
                    Text(m.rawValue)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(mode == m ? Color.hsAccent : .secondary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background {
                            if mode == m {
                                Capsule().fill(Color.hsCanvas).matchedGeometryEffect(id: "mode", in: modeSpace)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Capsule().fill(Color.hsSurface))
    }

    // MARK: - Folhas de medidas

    @ViewBuilder
    private func measureSheet(_ target: MeasureTarget) -> some View {
        switch target {
        case .wall(let wall):
            WallMeasureSheet(length: wall.length, height: wall.height) { length, height, allWalls in
                guard var d = drawn else { return }
                d.setLength(length, of: wall.id)
                for i in d.walls.indices where allWalls || d.walls[i].id == wall.id {
                    d.walls[i].height = height
                }
                d.clampInsets()
                drawn = d
                saveDrawn()
            }
        case .inset(let inset, let wallLength):
            InsetMeasureSheet(kind: inset.kind, width: inset.width, height: inset.height, sill: inset.sill,
                              depth: inset.depth ?? 0, maxWidth: wallLength) { width, height, sill, depth in
                guard var d = drawn, let i = d.insets.firstIndex(where: { $0.id == inset.id }) else { return }
                d.insets[i].width = width
                d.insets[i].height = height
                d.insets[i].sill = sill
                d.insets[i].depth = depth > 0 ? depth : nil
                d.clampInsets()
                drawn = d
                saveDrawn()
            }
        }
    }

    // MARK: - Textos

    private var title: String {
        switch subject {
        case .room(let item): return store.rooms.first { $0.id == item.id }?.name ?? item.name
        case .house(let group): return store.houseName(for: group.id) ?? "Casa"
        case .manual(let project): return store.manualProjects.first { $0.id == project.id }?.name ?? project.name
        case .sample: return sampleName
        }
    }

    private var subtitle: String {
        let edited = hasDrawnOverride ? " · paredes editadas" : ""
        switch subject {
        case .room(let item): return item.date.formatted(date: .abbreviated, time: .shortened) + edited
        case .house(let group): return "\(group.rooms.count) cômodos · " + group.date.formatted(date: .abbreviated, time: .omitted) + edited
        case .manual(let project): return "Planta desenhada · " + project.date.formatted(date: .abbreviated, time: .omitted)
        case .sample: return "exemplo embutido"
        }
    }

    private var fileName: String {
        switch subject {
        case .house(let group): return title + " " + group.date.formatted(.dateTime.day().month().hour().minute())
        default: return title
        }
    }

    private var editsKey: UUID? {
        switch subject {
        case .room(let item): return item.id
        case .house(let group): return group.id
        case .manual(let project): return project.id
        case .sample: return nil
        }
    }

    private var isScan: Bool {
        switch subject {
        case .room, .house, .sample: return true
        case .manual: return false
        }
    }

    private var hasDrawnOverride: Bool { isScan && drawn != nil }

    private func objectsSummary(_ plan: FloorPlan) -> String {
        let counts = PlanCatalog.counts(plan.objects)
        guard !counts.isEmpty else { return "Nenhum" }
        let names = counts.prefix(3).map { PlanCatalog.name($0.category) }.joined(separator: ", ")
        return counts.count > 3 ? names + " +\(counts.count - 3)" : names
    }

    // MARK: - Carregamento

    @MainActor
    private func load() async {
        guard basePlan == nil else { return }
        if let key = editsKey {
            edits = store.edits(for: key)
            if let saved = store.drawnPlan(for: key) {
                drawn = saved
                applyDrawn()
                if case .manual = subject { startManual(saved) }
                if case .house = subject { await loadScanGeometry(keepCurrent: true) }
                return
            }
        }
        if case .manual = subject {
            let empty = DrawnPlan()
            drawn = empty
            applyDrawn()
            startManual(empty)
            return
        }
        await loadScanGeometry(keepCurrent: false)
    }

    /// Plantas desenhadas abrem na planta, já editando as paredes se estiverem vazias.
    private func startManual(_ plan: DrawnPlan) {
        mode = .plan
        if plan.walls.isEmpty { tool = .drawWall }
    }

    /// Lê a geometria do scan. Com `keepCurrent`, só guarda a estrutura (para exportar), sem trocar a planta.
    @MainActor
    private func loadScanGeometry(keepCurrent: Bool) async {
        var scanned: ScanGeometry?
        switch subject {
        case .room(let item):
            scanned = ScanGeometry(room: item.room)
        case .sample:
            scanned = SampleApartment.geometry
        case .house(let group):
            if !keepCurrent { busy = "Montando a casa…" }
            defer { busy = nil }
            do {
                let built = try await HouseBuilder.build(from: group.rooms.map(\.room))
                structure = built
                scanned = ScanGeometry(structure: built)
            } catch {
                if !keepCurrent { message = "Não foi possível montar a casa: \(error.localizedDescription)" }
            }
        case .manual:
            break
        }
        if let scanned { scanGeometry = scanned }
        guard !keepCurrent, let scanned else { return }
        geometry = scanned
        basePlan = FloorPlan(geometry: scanned)
        geometryVersion += 1
    }

    /// Planta gravada deste projeto. A aba "Medir em AR" também a altera.
    private var storedPlan: DrawnPlan? { editsKey.flatMap { store.drawnPlan(for: $0) } }

    /// Recebe o que mudou no AR com esta tela aberta. Entra no histórico, então dá para desfazer.
    private func adopt(_ saved: DrawnPlan?) {
        guard basePlan != nil, let key = editsKey, let saved, saved != drawn else { return }
        selected = nil
        wallSelection = nil
        edits = store.edits(for: key)
        drawn = saved
        applyDrawn()
        recordHistory()
    }

    private func applyDrawn() {
        guard let drawn else { return }
        let g = drawn.geometry()
        geometry = g
        basePlan = FloorPlan(geometry: g, align: false)
        geometryVersion += 1
    }

    // MARK: - Edição

    private func setTool(_ newTool: PlanTool) {
        if newTool == .walls || newTool == .drawWall { ensureDrawn() }
        tool = newTool
        if newTool != .furniture && newTool != .view { selected = nil }
        if newTool == .view || newTool == .furniture { wallSelection = nil }
    }

    /// Converte o scan em planta editável (uma vez), levando junto os ajustes dos móveis.
    private func ensureDrawn() {
        guard drawn == nil, let plan else { return }
        drawn = DrawnPlan(from: plan)
        edits = PlanEdits()
        selected = nil
        saveEdits()
        saveDrawn()
    }

    private func addInset(_ kind: DrawnPlan.InsetKind, to wallID: UUID) {
        drawn?.addInset(kind, to: wallID)
        if let last = drawn?.insets.last { wallSelection = .inset(last.id) }
        saveDrawn()
    }

    private func addItem(_ category: String) {
        ensureDrawn()
        guard var d = drawn else { return }
        let size = PlanCatalog.defaultSize(category)
        let b = basePlan?.bounds ?? .null
        let center = b.isNull ? CGPoint(x: 2, y: 2) : CGPoint(x: b.midX, y: b.midY)
        d.items.append(DrawnPlan.Item(category: category, center: center, width: size.width,
                                      depth: size.depth, height: size.height, angle: 0))
        drawn = d
        selected = d.items.count - 1
        showFurniture = true
        saveDrawn()
    }

    /// Há algo para restaurar?
    private var canRestore: Bool {
        switch subject {
        case .manual(let project):
            return drawn != (store.originalPlan(for: project.id) ?? DrawnPlan()) || !edits.isEmpty
        default:
            return drawn != nil || !edits.isEmpty
        }
    }

    /// Volta ao scan original (ou à planta como foi criada). Pode ser desfeito.
    @MainActor
    private func restoreOriginal() async {
        let original: Snapshot
        if case .manual(let project) = subject {
            original = Snapshot(drawn: store.originalPlan(for: project.id) ?? DrawnPlan(), edits: PlanEdits())
        } else {
            original = Snapshot(drawn: nil, edits: PlanEdits())
        }
        await apply(original)
        recordHistory()
    }

    private func saveEdits() {
        if let key = editsKey { store.setEdits(edits, for: key) }
        recordHistory()
    }

    private func saveDrawn() {
        if let key = editsKey, let drawn { store.setDrawnPlan(drawn, for: key) }
        recordHistory()
    }

    // MARK: - Desfazer / refazer

    /// Registra o estado atual como uma alteração (se mudou desde a última).
    private func recordHistory() {
        let now = Snapshot(drawn: drawn, edits: edits)
        guard let previous = committed else {
            committed = now
            return
        }
        guard previous != now else { return }
        undoStack.append(previous)
        if undoStack.count > 60 { undoStack.removeFirst() }
        redoStack.removeAll()
        committed = now
    }

    @MainActor
    private func undo() async {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(Snapshot(drawn: drawn, edits: edits))
        await apply(previous)
        committed = previous
    }

    @MainActor
    private func redo() async {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(Snapshot(drawn: drawn, edits: edits))
        await apply(next)
        committed = next
    }

    /// Aplica um estado salvo: planta, móveis, arquivo em disco e 3D.
    @MainActor
    private func apply(_ snapshot: Snapshot) async {
        selected = nil
        wallSelection = nil
        edits = snapshot.edits
        drawn = snapshot.drawn
        if let key = editsKey {
            store.setEdits(snapshot.edits, for: key)
            store.setDrawnPlan(snapshot.drawn, for: key)
        }
        if let d = snapshot.drawn {
            // Atualiza já (o onChange também chamaria, mas um quadro depois).
            let g = d.geometry()
            geometry = g
            basePlan = FloorPlan(geometry: g, align: false)
            geometryVersion += 1
        } else {
            if editingWalls { tool = .furniture }
            if let scanGeometry {
                geometry = scanGeometry
                basePlan = FloorPlan(geometry: scanGeometry)
                geometryVersion += 1
            } else {
                await loadScanGeometry(keepCurrent: false)
            }
        }
    }

    private func applyRename() {
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        switch subject {
        case .room(let item): store.rename(roomID: item.id, to: name)
        case .house(let group): store.setHouseName(name, for: group.id)
        case .manual(let project): store.renameManualProject(project.id, to: name)
        case .sample: sampleName = name
        }
    }

    // MARK: - AR e exportação

    private var arProject: ARProject? {
        switch subject {
        case .room(let item): return .room(item.id)
        case .house(let group): return .house(group.id)
        case .manual(let project): return .manual(project.id)
        case .sample: return nil
        }
    }

    /// Quick Look com a aba AR: coloca o modelo no ambiente em tamanho real.
    @MainActor
    private func openAR() async {
        busy = "Preparando AR…"
        defer { busy = nil }
        do {
            previewURL = try await makeUSDZ(preview: true)
        } catch {
            message = "Erro ao abrir em AR: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func export(_ kind: ExportKind) async {
        busy = "Exportando…"
        defer { busy = nil }
        do {
            let url: URL
            switch kind {
            case .usdz:
                url = try await makeUSDZ(preview: false)
            case .obj:
                let usdz = try await makeUSDZ(preview: false)
                url = try await Task.detached(priority: .userInitiated) { try Exporter.obj(from: usdz) }.value
            case .pdf, .png:
                guard let plan else { throw ExportError.unavailable }
                let files = try Exporter.floorPlan(plan, title: title, name: fileName)
                url = kind == .png ? (files.png ?? files.pdf) : files.pdf
            }
            shared = SharedFile(url: url)
        } catch {
            message = "Erro ao exportar: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func makeUSDZ(preview: Bool) async throws -> URL {
        // Plantas desenhadas ou editadas: exporta a própria cena 3D do app.
        if drawn != nil || isSampleOrManual {
            guard let geometry, let basePlan else { throw ExportError.unavailable }
            let result = DollhouseBuilder.build(geometry: geometry, rotation: basePlan.rotation, edits: edits)
            return try Exporter.usdz(scene: result.scene, name: fileName)
        }
        switch subject {
        case .room(let item):
            let room = item.room, id = item.id, name = fileName
            return try await Task.detached(priority: .userInitiated) { () throws -> URL in
                if preview { return try Exporter.previewUSDZ(room: room, id: id) }
                return try Exporter.usdz(room: room, name: name)
            }.value
        case .house:
            guard let structure else { throw ExportError.unavailable }
            let name = fileName
            return try await Task.detached(priority: .userInitiated) {
                try Exporter.usdz(structure: structure, name: name)
            }.value
        case .sample, .manual:
            throw ExportError.unavailable
        }
    }

    private var isSampleOrManual: Bool {
        switch subject {
        case .sample, .manual: return true
        case .room, .house: return false
        }
    }
}

// MARK: - Folhas de medidas

/// Comprimento e altura de uma parede.
struct WallMeasureSheet: View {
    @State var length: Double
    @State var height: Double
    @State private var allWalls = false
    let onSave: (Double, Double, Bool) -> Void
    @Environment(\.dismiss) private var dismiss

    init(length: Double, height: Double, onSave: @escaping (Double, Double, Bool) -> Void) {
        _length = State(initialValue: (length * 100).rounded() / 100)
        _height = State(initialValue: (height * 100).rounded() / 100)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    MeterField(title: "Comprimento", value: $length)
                    MeterField(title: "Altura (pé-direito)", value: $height)
                    Toggle("Aplicar a altura em todas as paredes", isOn: $allWalls)
                } footer: {
                    Text("O início da parede fica parado; o fim se move e leva junto as paredes ligadas a ele.")
                }
            }
            .navigationTitle("Medidas da parede")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salvar") {
                        onSave(max(length, 0.1), min(max(height, 1), 10), allWalls)
                        dismiss()
                    }
                }
            }
        }
    }
}

/// Medidas de uma porta, janela, vão, nicho ou viga.
struct InsetMeasureSheet: View {
    let kind: DrawnPlan.InsetKind
    @State var width: Double
    @State var height: Double
    @State var sill: Double
    @State var depth: Double
    let maxWidth: Double
    let onSave: (Double, Double, Double, Double) -> Void
    @Environment(\.dismiss) private var dismiss

    init(kind: DrawnPlan.InsetKind, width: Double, height: Double, sill: Double, depth: Double, maxWidth: Double,
         onSave: @escaping (Double, Double, Double, Double) -> Void) {
        self.kind = kind
        _width = State(initialValue: (width * 100).rounded() / 100)
        _height = State(initialValue: (height * 100).rounded() / 100)
        _sill = State(initialValue: (sill * 100).rounded() / 100)
        _depth = State(initialValue: (depth * 100).rounded() / 100)
        self.maxWidth = maxWidth
        self.onSave = onSave
    }

    private var hasSill: Bool { kind == .window || kind == .niche }
    private var hasDepth: Bool { kind == .window || kind == .niche }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    MeterField(title: kind == .beam ? "Largura da viga" : "Largura", value: $width)
                    MeterField(title: kind == .beam ? "Quanto desce do teto" : "Altura", value: $height)
                    if hasSill { MeterField(title: kind == .niche ? "Altura do chão" : "Peitoril (altura do chão)", value: $sill) }
                    if hasDepth { MeterField(title: kind == .niche ? "Profundidade" : "Recuo até o vidro", value: $depth) }
                } footer: {
                    switch kind {
                    case .beam: Text("A viga sai desta parede e atravessa o cômodo até a parede da frente. Arraste na planta para mudar a posição.")
                    case .niche: Text("O nicho é um recorte na parede com fundo, como a prateleira embutida do banheiro.")
                    case .window: Text("Use o recuo quando a janela fica dentro de um vão fundo, com parapeito.")
                    default: EmptyView()
                    }
                }
            }
            .navigationTitle(kind.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salvar") {
                        onSave(min(max(width, kind == .beam ? 0.05 : 0.2), maxWidth),
                               max(height, kind == .beam ? 0.05 : 0.2),
                               hasSill ? max(sill, 0) : 0,
                               hasDepth ? min(max(depth, 0), 2) : 0)
                        dismiss()
                    }
                }
            }
        }
    }
}

/// Campo numérico em metros (aceita vírgula).
struct MeterField: View {
    let title: String
    @Binding var value: Double

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField(title, value: $value, format: .number.precision(.fractionLength(0...2)))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 110)
                Text("m").foregroundStyle(.secondary)
            }
        }
    }
}
