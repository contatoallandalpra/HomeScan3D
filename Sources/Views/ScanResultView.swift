import SwiftUI
import QuickLook
import RoomPlan

/// Resultado do scan: 3D interativo e planta 2D, estatísticas, objetos detectados,
/// medidas, edição da planta, AR em tamanho real e exportações.
struct ScanResultView: View {
    enum Subject {
        case room(ScannedRoom)
        case house(SessionGroup)
        case sample
    }

    private enum Mode: String, CaseIterable, Identifiable {
        case model3D = "3D", plan = "Planta"
        var id: String { rawValue }
    }

    private enum ExportKind { case usdz, obj, pdf, png }

    let subject: Subject

    @EnvironmentObject private var store: ProjectStore
    @Environment(\.dismiss) private var dismiss
    @Namespace private var modeSpace

    @State private var mode: Mode = .model3D
    @State private var geometry: ScanGeometry?
    @State private var basePlan: FloorPlan?
    @State private var structure: CapturedStructure?
    @State private var edits = PlanEdits()

    @State private var showFurniture = true
    @State private var showMeasures = false
    @State private var editing = false
    @State private var selected: Int?
    @State private var fullscreen = false
    @State private var cameraReset = 0

    @State private var showObjects = false
    @State private var showMeasurements = false
    @State private var renaming = false
    @State private var draftName = ""
    @State private var sampleName = "Apartamento exemplo"

    @State private var busy: String?
    @State private var message: String?
    @State private var previewURL: URL?
    @State private var shared: SharedFile?

    private var plan: FloorPlan? { basePlan?.applying(edits) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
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
        .task { await load() }
        .sheet(isPresented: $showObjects) {
            DetectedObjectsSheet(counts: PlanCatalog.counts(plan?.objects ?? []))
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showMeasurements) {
            if let plan { MeasurementsSheet(measurements: plan.measurements).presentationDetents([.medium, .large]) }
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
    }

    // MARK: - Cabeçalho

    private var header: some View {
        HStack {
            CircleIconButton(systemName: "chevron.left") { dismiss() }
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
            }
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
                        GridBackdrop()
                        DollhouseView(geometry: geometry, rotation: basePlan.rotation, edits: edits,
                                      showFurniture: showFurniture, resetToken: cameraReset)
                    }
                    .onTapGesture(count: 2) { cameraReset += 1 }
                case .plan:
                    InteractivePlanView(plan: plan, edits: $edits, selected: $selected, editing: editing,
                                        showFurniture: showFurniture, showMeasures: showMeasures,
                                        onCommit: saveEdits)
                }
                overlayControls
            } else if busy == nil {
                ContentUnavailableView("Sem modelo", systemImage: "cube.transparent",
                                       description: Text("Não foi possível montar o modelo deste scan."))
            }
        }
    }

    private var overlayControls: some View {
        VStack(spacing: 10) {
            if mode == .plan && editing { editBar }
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
                            .foregroundStyle(showMeasures ? Color.hsAccent : .secondary)
                            .pillStyle()
                    }
                }
                Spacer()
                if mode == .model3D {
                    Text("Arraste para girar · pinça para zoom")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Color(white: 0.13).opacity(0.94)))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                } else {
                    Button {
                        withAnimation(.snappy) {
                            editing.toggle()
                            if !editing { selected = nil }
                        }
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

    private var editBar: some View {
        HStack(spacing: 8) {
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
                Text("Toque num móvel para selecionar e arraste para mover.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Capsule().fill(Color(white: 0.13).opacity(0.94)))
            }
            Spacer()
            if !edits.isEmpty {
                Button {
                    edits = PlanEdits()
                    selected = nil
                    saveEdits()
                } label: { Label("Restaurar", systemImage: "arrow.uturn.backward").pillStyle() }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    // MARK: - Painel inferior

    private var panel: some View {
        VStack(alignment: .leading, spacing: 16) {
            Capsule()
                .fill(Color(white: 0.3))
                .frame(width: 40, height: 5)
                .frame(maxWidth: .infinity)

            HStack {
                Text(title)
                    .font(.title2.bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer()
                modePicker
            }

            if let plan {
                StatsRow(items: [
                    (plan.walls.count, "Paredes"),
                    (plan.doors.count, "Portas"),
                    (plan.windows.count, "Janelas"),
                    (plan.objects.count, "Objetos"),
                ])

                DisclosureCard(title: "Objetos detectados", detail: objectsSummary(plan)) { showObjects = true }
                DisclosureCard(title: "Medidas", detail: PlanFormat.summary(plan.measurements)) { showMeasurements = true }
            }

            HStack(spacing: 12) {
                Button { Task { await openAR() } } label: {
                    Label("Ver em AR · tamanho real", systemImage: "arkit")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 56)
                        .background(Capsule().fill(Color.hsAccent))
                }
                .buttonStyle(.plain)

                Menu {
                    Button { Task { await export(.usdz) } } label: { Label("Modelo 3D (USDZ)", systemImage: "cube") }
                    Button { Task { await export(.obj) } } label: { Label("Modelo 3D (OBJ)", systemImage: "cube.transparent") }
                    Button { Task { await export(.pdf) } } label: { Label("Planta em PDF", systemImage: "doc.richtext") }
                    Button { Task { await export(.png) } } label: { Label("Planta em imagem (PNG)", systemImage: "photo") }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 56, height: 56)
                        .background(Circle().fill(Color(white: 0.13)))
                }
            }
            .disabled(busy != nil || plan == nil)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28, style: .continuous)
                .fill(Color(white: 0.045))
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private var modePicker: some View {
        HStack(spacing: 0) {
            ForEach(Mode.allCases) { m in
                Button {
                    withAnimation(.snappy) {
                        mode = m
                        if m == .model3D { editing = false; selected = nil }
                    }
                } label: {
                    Text(m.rawValue)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(mode == m ? Color.hsAccent : .secondary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background {
                            if mode == m {
                                Capsule().fill(Color.black).matchedGeometryEffect(id: "mode", in: modeSpace)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Capsule().fill(Color(white: 0.14)))
    }

    // MARK: - Textos

    private var title: String {
        switch subject {
        case .room(let item): return store.rooms.first { $0.id == item.id }?.name ?? item.name
        case .house(let group): return store.houseName(for: group.id) ?? "Casa"
        case .sample: return sampleName
        }
    }

    private var subtitle: String {
        switch subject {
        case .room(let item): return item.date.formatted(date: .abbreviated, time: .shortened)
        case .house(let group): return "\(group.rooms.count) cômodos · " + group.date.formatted(date: .abbreviated, time: .omitted)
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
        case .sample: return nil
        }
    }

    private func objectsSummary(_ plan: FloorPlan) -> String {
        let counts = PlanCatalog.counts(plan.objects)
        guard !counts.isEmpty else { return "Nenhum" }
        let names = counts.prefix(3).map { PlanCatalog.name($0.category) }.joined(separator: ", ")
        return counts.count > 3 ? names + " +\(counts.count - 3)" : names
    }

    // MARK: - Ações

    @MainActor
    private func load() async {
        guard basePlan == nil else { return }
        if let key = editsKey { edits = store.edits(for: key) }
        switch subject {
        case .room(let item):
            geometry = ScanGeometry(room: item.room)
        case .sample:
            geometry = SampleApartment.geometry
        case .house(let group):
            busy = "Montando a casa…"
            defer { busy = nil }
            do {
                let built = try await HouseBuilder.build(from: group.rooms.map(\.room))
                structure = built
                geometry = ScanGeometry(structure: built)
            } catch {
                message = "Não foi possível montar a casa: \(error.localizedDescription)"
            }
        }
        if let geometry { basePlan = FloorPlan(geometry: geometry) }
    }

    private func saveEdits() {
        guard let key = editsKey else { return }
        store.setEdits(edits, for: key)
    }

    private func applyRename() {
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        switch subject {
        case .room(let item): store.rename(roomID: item.id, to: name)
        case .house(let group): store.setHouseName(name, for: group.id)
        case .sample: sampleName = name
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
        case .sample:
            guard let geometry, let basePlan else { throw ExportError.unavailable }
            let result = DollhouseBuilder.build(geometry: geometry, rotation: basePlan.rotation, edits: edits)
            return try Exporter.usdz(scene: result.scene, name: fileName)
        }
    }
}
