import ARKit
import AVFoundation
import RoomPlan
import SwiftUI

/// Aba "Medir em AR": trena, caixas e móveis em tamanho real sobre a câmera.
/// Com um projeto aberto, edita a mesma planta das abas 2D e 3D.
struct ARMeasureScreen: View {
    /// A aba está visível. Fora dela a câmera fica desligada.
    let active: Bool

    @EnvironmentObject private var store: ProjectStore
    @EnvironmentObject private var router: AppRouter
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var ar = ARMeasureController()

    @State private var permission = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var project: ARProject?
    @State private var picking = false
    @State private var choosingWall = false
    @State private var editing = false
    /// Móvel escolhido no menu, à espera das medidas.
    @State private var adding: NewItem?
    /// Últimas medidas usadas em cada tipo de móvel.
    @State private var lastSizes: [String: DrawnPlan.Item] = [:]

    private struct NewItem: Identifiable {
        let item: DrawnPlan.Item
        var id: String { item.category }
    }
    @State private var naming = false
    @State private var name = ""
    @State private var confirmDiscard = false
    /// Projeto pedido por outra tela, à espera da resposta sobre descartar a medição livre.
    @State private var waiting: ARProject?
    @State private var confirmRestart = false
    @State private var loading = false
    /// O que estava gravado na última vez que a planta daqui e a do projeto eram iguais.
    @State private var synced: Stored?

    private struct Stored: Equatable {
        var drawn: DrawnPlan?
        var edits: PlanEdits
    }

    private func stored(_ target: ARProject) -> Stored {
        Stored(drawn: store.drawnPlan(for: target.id), edits: store.edits(for: target.id))
    }

    var body: some View {
        ZStack {
            Color.hsCanvas.ignoresSafeArea()
            if !ARWorldTrackingConfiguration.isSupported {
                ContentUnavailableView("AR não disponível", systemImage: "arkit",
                                       description: Text("Este aparelho não tem suporte à medição em AR."))
            } else if permission == .authorized {
                ZStack {
                    ARMeasureView(controller: ar)
                    if aiming { reticle }
                }
                .ignoresSafeArea(edges: .top)
                VStack(spacing: 10) {
                    topBar
                    messages
                    Spacer()
                    controls
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
                if loading { ProgressView("Abrindo a planta…").padding(20).background(.black.opacity(0.8), in: Capsule()) }
            } else if permission == .notDetermined {
                ProgressView("Preparando a câmera…")
            } else {
                ContentUnavailableView {
                    Label("Sem acesso à câmera", systemImage: "camera")
                } description: {
                    Text("Permita o uso da câmera nos Ajustes para medir em AR.")
                } actions: {
                    Button("Abrir Ajustes") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }.buttonStyle(.borderedProminent)
                }
            }
        }
        .onChange(of: active, initial: true) { activityChanged() }
        .onChange(of: permission) { activityChanged() }
        .onChange(of: router.arRequest, initial: true) { _, request in
            guard let request else { return }
            router.arRequest = nil
            if request == project { return }
            if project == nil && hasContent {
                waiting = request
                confirmDiscard = true
            } else {
                open(request)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { permission = AVCaptureDevice.authorizationStatus(for: .video) }
        }
        .sheet(isPresented: $picking) { projectPicker }
        .sheet(isPresented: $choosingWall) {
            WallChooser(plan: ar.plan) { a, b in ar.beginAligning(a: a, b: b) }
        }
        .sheet(isPresented: $editing) {
            if let item = ar.selectedItem {
                ARItemSheet(item: item) { ar.updateSelected($0) }.presentationDetents([.medium, .large])
            }
        }
        .sheet(item: $adding) { new in
            ARItemSheet(item: new.item, isNew: true) { item in
                lastSizes[item.category] = item
                Task {
                    // Espera a folha fechar: um aviso mostrado antes disso se perderia.
                    try? await Task.sleep(for: .milliseconds(450))
                    ar.add(item.category, width: item.width, depth: item.depth, height: item.height,
                           elevation: item.elevation)
                }
            }
            .presentationDetents([.medium, .large])
        }
        .alert("Salvar como planta", isPresented: $naming) {
            TextField("Ex.: Quarto", text: $name)
            Button("Salvar") { saveNew() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("A planta fica na aba Projetos e continua ligada a esta tela.")
        }
        .alert(ar.notice ?? "", isPresented: Binding(get: { ar.notice != nil }, set: { if !$0 { ar.notice = nil } })) {
            Button("OK", role: .cancel) {}
        }
        .confirmationDialog("Descartar esta medição?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Descartar e continuar", role: .destructive) {
                if let waiting { open(waiting) } else { picking = true }
                waiting = nil
            }
            Button("Cancelar", role: .cancel) { waiting = nil }
        } message: {
            Text("As caixas, os móveis e as paredes marcados aqui ainda não foram salvos como planta.")
        }
        .confirmationDialog("Recomeçar o rastreamento?", isPresented: $confirmRestart, titleVisibility: .visible) {
            Button("Recomeçar", role: .destructive) { ar.restartTracking() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("A planta continua salva, mas será preciso encaixá-la no cômodo de novo. As medidas da trena são apagadas.")
        }
    }

    // MARK: - Partes

    private var aiming: Bool { ar.aligning != nil || ar.tool != .none || !ar.aligned }

    private var reticle: some View {
        ZStack {
            Circle().stroke(.white, lineWidth: 2).frame(width: 34, height: 34)
            Circle().fill(ar.aimReady ? Color.green : .white.opacity(0.5)).frame(width: 7, height: 7)
        }
        .shadow(radius: 3)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Button {
                if project == nil && hasContent { confirmDiscard = true } else { picking = true }
            } label: {
                Label(projectName, systemImage: "folder").lineLimit(1).pillStyle()
            }
            Spacer(minLength: 0)
            if project == nil && hasContent {
                Button { name = ""; naming = true } label: { Text("Salvar").pillStyle(prominent: true) }
            }
            CircleIconButton(systemName: "arrow.uturn.backward", size: 40) { ar.undo() }
                .disabled(!ar.canUndo).opacity(ar.canUndo ? 1 : 0.4)
                .accessibilityLabel("Desfazer")
            Menu {
                Toggle("Mostrar paredes", isOn: $ar.showWalls)
                Toggle("Medidas de todos os móveis", isOn: $ar.showDimensions)
                if ar.hasTapes {
                    Button { ar.clearTapes() } label: { Label("Apagar medidas da trena", systemImage: "eraser") }
                }
                if project != nil {
                    Button { startAligning() } label: { Label("Encaixar de novo", systemImage: "square.dashed") }
                }
                Button(role: .destructive) { confirmRestart = true } label: {
                    Label("Recomeçar rastreamento", systemImage: "arrow.counterclockwise")
                }
            } label: {
                Image(systemName: "ellipsis").font(.headline).frame(width: 40, height: 40)
                    .background(Color.hsSurface, in: Circle())
            }
            .accessibilityLabel("Mais opções")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.top, 6)
    }

    @ViewBuilder
    private var messages: some View {
        LiveReadout(live: ar.live)
        if let text = ar.status ?? instruction {
            Text(text).font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 18))
        }
        if ar.relocalizing {
            Button("Não consigo, recomeçar") { confirmRestart = true }
                .font(.subheadline).buttonStyle(.bordered)
        }
    }

    private var instruction: String? {
        if let step = ar.aligning {
            return step.firstCorner == nil
                ? "Mire no canto 1 da parede e toque em Marcar. Se houver móveis na frente, mire mais alto, no mesmo canto."
                : "Agora mire no canto 2 da mesma parede, em qualquer altura, e toque em Marcar."
        }
        if !ar.aligned {
            return ar.plan.walls.isEmpty
                ? "Esta planta não tem paredes. Mire no chão onde ela deve ficar."
                : "Encaixe a planta no cômodo: escolha uma parede que você consiga ver de canto a canto."
        }
        switch ar.tool {
        case .none:
            if ar.selected != nil {
                return ar.knowsResize ? nil : "Arraste o móvel para mover. Puxe as bolinhas laranja para mudar o tamanho."
            }
            return hasContent || ar.hasTapes ? nil : "Escolha uma ferramenta ou coloque um móvel no chão."
        case .tape:
            return ar.draft.isEmpty ? "Mire no primeiro ponto e toque em +." : "Mire no outro ponto e toque em +."
        case .box:
            switch ar.draft.count {
            case 0: return "Mire no primeiro canto, no chão."
            case 1: return "Mire no segundo canto, para definir a largura."
            case 2: return "Afaste a mira para definir a profundidade."
            default: return "Suba a mira até a altura desejada, ou toque em Só área."
            }
        case .wall:
            return ar.draft.isEmpty ? "Mire num canto do cômodo, no encontro com o chão." : "Mire no próximo canto. Volte ao primeiro para fechar."
        }
    }

    @ViewBuilder
    private var controls: some View {
        if ar.aligning != nil {
            HStack(spacing: 24) {
                Button("Cancelar") { ar.cancelAligning() }.buttonStyle(.bordered)
                Button { ar.mark() } label: { Label("Marcar", systemImage: "scope").pillStyle(prominent: true) }
                    .disabled(!ar.aimReady)
            }
            .foregroundStyle(.white)
        } else if !ar.aligned {
            Button {
                if ar.plan.walls.isEmpty { ar.placeHere() } else { choosingWall = true }
            } label: {
                Label(ar.plan.walls.isEmpty ? "Colocar aqui" : "Escolher parede", systemImage: "square.dashed")
                    .foregroundStyle(.white).pillStyle(prominent: true)
            }
        } else {
            VStack(spacing: 12) {
                if ar.canFlip && ar.selected == nil && ar.tool == .none {
                    Button { ar.flipAlignment() } label: {
                        Label("A planta está do outro lado da parede", systemImage: "arrow.left.arrow.right").pillStyle()
                    }
                }
                if ar.selectedItem != nil { itemControls }
                if ar.tool != .none { markControls }
                toolBar
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
        }
    }

    @ViewBuilder
    private var itemControls: some View {
        if let item = ar.selectedItem {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    // Transforma a caixa marcada em mesa, armário etc., mantendo as medidas.
                    Menu {
                        ForEach(["box"] + PlanCatalog.addable, id: \.self) { category in
                            Button {
                                var changed = item
                                changed.category = category
                                ar.updateSelected(changed)
                            } label: { Label(PlanCatalog.name(category), systemImage: PlanCatalog.icon(category)) }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(PlanCatalog.name(item.category)).lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down").font(.caption2)
                        }
                        .pillStyle()
                    }
                    .accessibilityLabel("Tipo de móvel")
                    Button { editing = true } label: {
                        Label(ARMeasureController.sizeText(item), systemImage: "pencil")
                            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7).pillStyle()
                    }
                    .accessibilityLabel("Editar medidas")
                }
                HStack(spacing: 18) {
                    CircleIconButton(systemName: "trash", size: 46) { ar.removeSelected() }.accessibilityLabel("Apagar")
                    CircleIconButton(systemName: "plus.square.on.square", size: 46) { ar.duplicateSelected() }
                        .accessibilityLabel("Duplicar")
                    CircleIconButton(systemName: "rotate.right", size: 46) { ar.turnQuarter() }.accessibilityLabel("Girar 90 graus")
                    Button { ar.straighten() } label: { Text("Alinhar").pillStyle() }
                        .accessibilityLabel("Alinhar com a parede")
                }
                AngleDial(live: ar.live, onTurn: { ar.turn(by: $0) }, onEnd: { ar.endTurn() })
            }
        }
    }

    private var markControls: some View {
        HStack(spacing: 24) {
            Button { ar.setTool(ar.tool) } label: { Text(ar.tool == .wall ? "Concluir" : "Cancelar").pillStyle() }
            Button { ar.mark() } label: {
                Image(systemName: ar.tool == .box && ar.draft.count == 3 ? "checkmark" : "plus")
                    .font(.title.weight(.semibold)).frame(width: 66, height: 66)
                    .background(Color.hsAction, in: Circle())
                    .overlay(Circle().stroke(.white, lineWidth: 2))
            }
            .disabled(!ar.aimReady).opacity(ar.aimReady ? 1 : 0.5)
            .accessibilityLabel("Marcar ponto")
            if ar.tool == .box && ar.draft.count == 3 {
                Button { ar.finishFlat() } label: { Text("Só área").pillStyle() }
            } else {
                Text("Cancelar").pillStyle().hidden()
            }
        }
    }

    private func newItem(_ category: String) -> DrawnPlan.Item {
        if let last = lastSizes[category] { return last }
        let size = PlanCatalog.defaultSize(category)
        return DrawnPlan.Item(category: category, center: .zero, width: size.width, depth: size.depth,
                              height: size.height, angle: 0, elevation: category == "television" ? 1.0 : nil)
    }

    private var toolBar: some View {
        HStack(spacing: 6) {
            toolButton(.tape, "Trena", "ruler")
            toolButton(.box, "Caixa", "cube")
            toolButton(.wall, "Parede", "square.split.2x2")
            Menu {
                ForEach(PlanCatalog.addable, id: \.self) { category in
                    Button { adding = NewItem(item: newItem(category)) } label: {
                        Label(PlanCatalog.name(category), systemImage: PlanCatalog.icon(category))
                    }
                }
            } label: { toolLabel("Móvel", "sofa", active: false) }
        }
        .padding(6)
        .background(Color.hsSurface.opacity(0.94), in: RoundedRectangle(cornerRadius: 20))
    }

    private func toolButton(_ tool: ARMeasureController.Tool, _ title: String, _ icon: String) -> some View {
        Button { ar.setTool(tool) } label: { toolLabel(title, icon, active: ar.tool == tool) }
    }

    private func toolLabel(_ title: String, _ icon: String, active: Bool) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.title3)
            Text(title).font(.caption.weight(.medium))
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, minHeight: 50)
        .background(active ? Color.hsAction : .clear, in: RoundedRectangle(cornerRadius: 15))
        .contentShape(Rectangle())
    }

    // MARK: - Projeto

    private var hasContent: Bool { !ar.plan.items.isEmpty || !ar.plan.walls.isEmpty }

    private var projectName: String {
        switch project {
        case nil: return "Medição livre"
        case .room(let id)?: return store.rooms.first { $0.id == id }?.name ?? "Cômodo"
        case .house(let id)?: return store.houseName(for: id) ?? "Casa"
        case .manual(let id)?: return store.manualProjects.first { $0.id == id }?.name ?? "Planta"
        }
    }

    private var projectPicker: some View {
        NavigationStack {
            List {
                Section {
                    row("Medição livre", "ruler") { project = nil; ar.openFree() }
                } footer: {
                    Text("Meça e monte móveis sem uma planta. Depois dá para salvar como uma planta nova.")
                }
                if !store.rooms.isEmpty {
                    Section("Escaneados") {
                        ForEach(store.sessionGroups) { group in
                            if group.rooms.count >= 2 {
                                row(store.houseName(for: group.id) ?? "Casa", "house.fill") { open(.house(group.id)) }
                            }
                            ForEach(group.rooms) { room in row(room.name, "viewfinder") { open(.room(room.id)) } }
                        }
                    }
                }
                if !store.manualProjects.isEmpty {
                    Section("Plantas desenhadas") {
                        ForEach(store.manualProjects) { item in
                            row(item.name, "pencil.and.ruler") { open(.manual(item.id)) }
                        }
                    }
                }
            }
            .navigationTitle("Abrir em AR")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { picking = false } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button {
            picking = false
            action()
        } label: { Label(title, systemImage: icon) }
            .foregroundStyle(.primary)
    }

    private func open(_ target: ARProject) {
        Task {
            loading = true
            defer { loading = false }
            guard let plan = await plan(for: target) else {
                ar.notice = "Não foi possível abrir essa planta."
                return
            }
            project = target
            synced = stored(target)
            ar.open(plan)
            // Vai direto ao encaixe: sem ele a planta não aparece.
            if permission == .authorized && !plan.walls.isEmpty { choosingWall = true }
        }
    }

    /// A planta como aparece no editor 2D: a editada, se houver, ou a do scan, com os ajustes dos móveis.
    private func plan(for target: ARProject) async -> DrawnPlan? {
        let edits = store.edits(for: target.id)
        if let drawn = store.drawnPlan(for: target.id) { return drawn.applying(edits) }
        switch target {
        case .room(let id):
            guard let room = store.rooms.first(where: { $0.id == id }) else { return nil }
            return DrawnPlan(from: FloorPlan(room: room.room).applying(edits))
        case .house(let id):
            guard let group = store.sessionGroups.first(where: { $0.id == id }),
                  let built = try? await HouseBuilder.build(from: group.rooms.map(\.room)) else { return nil }
            return DrawnPlan(from: FloorPlan(structure: built).applying(edits))
        case .manual:
            return store.manualProjects.contains { $0.id == target.id } ? DrawnPlan() : nil
        }
    }

    private func save(_ plan: DrawnPlan) {
        guard let project else { return }
        store.setDrawnPlan(plan, for: project.id)
        // Os ajustes do editor 2D já foram incorporados à planta.
        store.setEdits(PlanEdits(), for: project.id)
        synced = stored(project)
    }

    private func saveNew() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let created = store.createManualProject(name: trimmed.isEmpty ? "Medição em AR" : trimmed, plan: ar.plan)
        project = .manual(created.id)
        synced = stored(.manual(created.id))
    }

    private func startAligning() {
        if ar.plan.walls.isEmpty { ar.placeHere() } else { choosingWall = true }
    }

    private func activityChanged() {
        guard active else { return ar.stop() }
        if permission == .notDetermined {
            Task {
                _ = await AVCaptureDevice.requestAccess(for: .video)
                permission = AVCaptureDevice.authorizationStatus(for: .video)
            }
        }
        guard permission == .authorized, ARWorldTrackingConfiguration.isSupported else { return }
        ar.onChange = { save($0) }
        ar.start()
        // Traz o que mudou no editor 2D enquanto a aba estava fechada.
        guard let current = project else { return }
        guard exists(current) else {
            project = nil
            ar.openFree()
            return
        }
        let now = stored(current)
        guard now != synced else { return }
        Task {
            guard let plan = await plan(for: current), project == current, stored(current) == now else { return }
            synced = now
            ar.refresh(plan)
        }
    }

    private func exists(_ target: ARProject) -> Bool {
        switch target {
        case .room(let id): return store.rooms.contains { $0.id == id }
        case .house(let id): return store.sessionGroups.contains { $0.id == id }
        case .manual(let id): return store.manualProjects.contains { $0.id == id }
        }
    }
}

/// Medida ao vivo, isolada para não redesenhar a tela inteira a cada quadro.
private struct LiveReadout: View {
    @ObservedObject var live: ARLiveInfo

    var body: some View {
        if let text = live.text {
            Text(text).font(.headline.monospacedDigit())
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(.black.opacity(0.72), in: Capsule())
        }
    }
}

/// Régua de giro: arraste para os lados. Cada ponto vale um terço de grau, então dá para ser preciso.
private struct AngleDial: View {
    @ObservedObject var live: ARLiveInfo
    let onTurn: (Double) -> Void
    let onEnd: () -> Void
    @GestureState private var dragging = false

    private static let pointsPerDegree = 3.0

    var body: some View {
        VStack(spacing: 2) {
            Text("\(Int(live.degrees.rounded()))°")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(live.snapped ? Color.green : .white)
            Canvas { context, size in
                let middle = size.width / 2
                let first = Int(((live.degrees - middle / Self.pointsPerDegree) / 5).rounded(.up))
                let last = Int(((live.degrees + middle / Self.pointsPerDegree) / 5).rounded(.down))
                for step in first...max(first, last) {
                    let x = middle + (Double(step * 5) - live.degrees) * Self.pointsPerDegree
                    let height: CGFloat = step % 18 == 0 ? 24 : step % 3 == 0 ? 16 : 9
                    let tick = CGRect(x: x - 0.75, y: (size.height - height) / 2, width: 1.5, height: height)
                    context.fill(Path(tick), with: .color(.white.opacity(step % 18 == 0 ? 1 : 0.55)))
                }
                context.fill(Path(CGRect(x: middle - 1.25, y: 2, width: 2.5, height: size.height - 4)),
                             with: .color(live.snapped ? .green : .orange))
            }
            .frame(height: 32)
        }
        .padding(.vertical, 6)
        .background(Color.hsSurface.opacity(0.94), in: RoundedRectangle(cornerRadius: 18))
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1)
                .updating($dragging) { _, state, _ in state = true }
                // A régua acompanha o dedo: puxar para a esquerda aumenta o ângulo.
                .onChanged { onTurn(-Double($0.translation.width) / Self.pointsPerDegree) }
        )
        // Também cobre o gesto cancelado pelo sistema, que não chama onEnded.
        .onChange(of: dragging) { _, active in if !active { onEnd() } }
        .accessibilityElement()
        .accessibilityLabel("Giro")
        .accessibilityValue("\(Int(live.degrees.rounded())) graus")
        .accessibilityAdjustableAction { direction in
            onTurn(direction == .increment ? 5 : -5)
            onEnd()
        }
    }
}

private struct ARMeasureView: UIViewRepresentable {
    let controller: ARMeasureController
    func makeUIView(context: Context) -> ARSCNView { controller.view }
    func updateUIView(_ view: ARSCNView, context: Context) {}
}

/// Mini planta para escolher a parede que será marcada no cômodo.
private struct WallChooser: View {
    let plan: DrawnPlan
    let onChoose: (CGPoint, CGPoint) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: UUID?

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("Toque numa parede que você consiga ver de canto a canto. Quanto mais longa, melhor o encaixe.")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                GeometryReader { geo in
                    let transform = PlanTransform(bounds: bounds, size: geo.size, padding: 36)
                    Canvas { context, _ in draw(in: &context, transform) }
                        .contentShape(Rectangle())
                        .gesture(SpatialTapGesture().onEnded { chosen = nearest(to: $0.location, transform) })
                }
                .background(Color.hsCanvas, in: RoundedRectangle(cornerRadius: 18))
                Text(chosenWall.map { "Parede de " + PlanFormat.meters($0.length) + ". Marque primeiro o canto 1, depois o 2." }
                     ?? "Nenhuma parede escolhida")
                    .font(.subheadline.monospacedDigit())
            }
            .padding()
            .navigationTitle("Encaixar a planta")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Continuar") {
                        if let wall = chosenWall { onChoose(wall.a, wall.b) }
                        dismiss()
                    }
                    .disabled(chosenWall == nil)
                }
            }
        }
        .onAppear { chosen = plan.walls.max { $0.length < $1.length }?.id }
    }

    private var chosenWall: DrawnPlan.Wall? { chosen.flatMap { plan.wall($0) } }

    private var bounds: CGRect {
        let points = plan.walls.flatMap { [$0.a, $0.b] }
        let xs = points.map(\.x), ys = points.map(\.y)
        guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        return CGRect(x: x0, y: y0, width: max(x1 - x0, 0.5), height: max(y1 - y0, 0.5))
    }

    private func draw(in context: inout GraphicsContext, _ t: PlanTransform) {
        for item in plan.items {
            var path = Path()
            path.addLines(item.corners.map { t.toView($0) })
            path.closeSubpath()
            context.stroke(path, with: .color(.white.opacity(0.35)), lineWidth: 1)
        }
        for wall in plan.walls {
            var path = Path()
            path.move(to: t.toView(wall.a))
            path.addLine(to: t.toView(wall.b))
            let on = wall.id == chosen
            context.stroke(path, with: .color(on ? .orange : .white.opacity(0.85)),
                           style: StrokeStyle(lineWidth: on ? 6 : 3, lineCap: .round))
        }
        guard let wall = chosenWall else { return }
        for (number, point) in [("1", wall.a), ("2", wall.b)] {
            let p = t.toView(point)
            context.fill(Path(ellipseIn: CGRect(x: p.x - 13, y: p.y - 13, width: 26, height: 26)), with: .color(.orange))
            context.draw(Text(number).font(.headline).foregroundStyle(.black), at: p)
        }
    }

    private func nearest(to p: CGPoint, _ t: PlanTransform) -> UUID? {
        func distance(_ wall: DrawnPlan.Wall) -> CGFloat {
            let a = t.toView(wall.a), b = t.toView(wall.b)
            let dx = b.x - a.x, dy = b.y - a.y, length = dx * dx + dy * dy
            let k = length > 0 ? max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length)) : 0
            return hypot(p.x - a.x - k * dx, p.y - a.y - k * dy)
        }
        return plan.walls.min { distance($0) < distance($1) }?.id
    }
}

/// Tipo e medidas exatas do móvel ou da caixa.
private struct ARItemSheet: View {
    @State var item: DrawnPlan.Item
    let isNew: Bool
    let onSave: (DrawnPlan.Item) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var elevation: Double

    init(item: DrawnPlan.Item, isNew: Bool = false, onSave: @escaping (DrawnPlan.Item) -> Void) {
        _item = State(initialValue: item)
        _elevation = State(initialValue: item.elevation ?? 0)
        self.isNew = isNew
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Tipo", selection: $item.category) {
                    ForEach(categories, id: \.self) { Text(PlanCatalog.name($0)).tag($0) }
                }
                Section("Medidas") {
                    MeterField(title: "Largura", value: $item.width)
                    MeterField(title: "Profundidade", value: $item.depth)
                    MeterField(title: "Altura", value: $item.height)
                    MeterField(title: "Altura do chão até a base", value: $elevation)
                }
            }
            .navigationTitle(isNew ? "Novo móvel" : "Editar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Colocar" : "Salvar") {
                        item.width = min(max(item.width, 0.02), 20)
                        item.depth = min(max(item.depth, 0.02), 20)
                        item.height = min(max(item.height, 0.01), 10)
                        item.elevation = elevation > 0.005 ? min(elevation, 10) : nil
                        onSave(item)
                        dismiss()
                    }
                }
            }
        }
    }

    private var categories: [String] {
        let all = ["box"] + PlanCatalog.addable
        return all.contains(item.category) ? all : all + [item.category]
    }
}
