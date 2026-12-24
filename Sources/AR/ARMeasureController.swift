import ARKit
import Combine
import SceneKit
import simd

/// Câmera, medições e móveis da aba "Medir em AR".
/// Tudo é guardado como `DrawnPlan`, o mesmo modelo do editor 2D e do 3D;
/// `alignment` diz onde essa planta está no cômodo real.
@MainActor
final class ARMeasureController: NSObject, ObservableObject {
    enum Tool: Equatable { case none, tape, box, wall }

    /// Encaixe da planta: marcar no chão os dois cantos de uma parede.
    struct Aligning: Equatable {
        var a: CGPoint
        var b: CGPoint
        var firstCorner: CGPoint?
        var length: Double { Double(hypot(b.x - a.x, b.y - a.y)) }
    }

    @Published private(set) var plan = DrawnPlan()
    @Published private(set) var selected: Int?
    @Published private(set) var tool: Tool = .none
    /// Pontos já marcados na medição em andamento (no mundo).
    @Published private(set) var draft: [SIMD3<Float>] = []
    @Published private(set) var aligning: Aligning?
    @Published private(set) var aligned = true
    @Published private(set) var canFlip = false
    @Published private(set) var canUndo = false
    /// O centro da tela está apontando para um lugar que dá para marcar.
    @Published private(set) var aimReady = false
    @Published private(set) var readout: String?
    @Published private(set) var status: String?
    @Published private(set) var relocalizing = false
    @Published private(set) var hasTapes = false
    @Published var notice: String?
    @Published var showWalls = true { didSet { rebuild() } }
    @Published var showDimensions = false { didSet { rebuild() } }

    /// Chamado a cada alteração concluída, para gravar no projeto aberto.
    var onChange: ((DrawnPlan) -> Void)?

    let view = ARSCNView(frame: .zero)
    private let planNode = SCNNode()
    private let tapeNode = SCNNode()
    private let draftNode = SCNNode()
    private var wallsNode = SCNNode()
    private var wallsDrawn: DrawnPlan?

    private var alignment = PlanAlignment()
    private var lastWall: (planA: CGPoint, planB: CGPoint, worldA: CGPoint, worldB: CGPoint)?
    private var floorY: Float?
    private var floorArea: Float = 0
    private var aim: SIMD3<Float>?
    private var undoStack: [DrawnPlan] = []

    private var running = false
    private var pausing = false
    private var everRan = false
    private var worldMap: ARWorldMap?
    private var runToken = 0

    private var dragStart: DrawnPlan?
    private var dragOffset = CGPoint.zero
    private var turnStart: (plan: DrawnPlan, angle: Double)?

    override init() {
        super.init()
        view.scene = SCNScene()
        view.autoenablesDefaultLighting = false
        view.automaticallyUpdatesLighting = false
        view.session.delegate = self
        for node in [planNode, tapeNode, draftNode] { view.scene.rootNode.addChildNode(node) }
        planNode.isHidden = true

        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(UIRotationGestureRecognizer(target: self, action: #selector(rotated)))
    }

    // MARK: - Sessão

    /// Liga a câmera. Se já havia uma medição, pede ao ARKit para reencontrar o mesmo lugar.
    func start() {
        guard !running else { return }
        running = true
        runToken += 1
        if pausing {
            // Voltou antes de a câmera desligar: a sessão ainda está valendo.
            pausing = false
        } else if worldMap != nil || !everRan {
            everRan = true
            run(map: worldMap)
        } else {
            restartTracking()
            if !aligned { notice = "O iPhone perdeu a referência do cômodo. Encaixe a planta de novo." }
        }
    }

    /// Desliga a câmera ao sair da aba, guardando o mapa do ambiente para a volta.
    func stop() {
        guard running else { return }
        running = false
        pausing = true
        runToken += 1
        let token = runToken
        let session = view.session
        session.getCurrentWorldMap { [weak self] map, _ in
            DispatchQueue.main.async {
                guard let self, self.runToken == token else { return }
                self.pausing = false
                if let map { self.worldMap = map }
                session.pause()
            }
        }
    }

    /// Recomeça o rastreamento do zero (o encaixe anterior deixa de valer).
    func restartTracking() {
        worldMap = nil
        clearTapes()
        resetDraft()
        aligned = plan.walls.isEmpty && plan.items.isEmpty
        aligning = nil
        selected = nil
        lastWall = nil
        canFlip = false
        alignment = PlanAlignment()
        run(map: nil)
        rebuild()
    }

    private func run(map: ARWorldMap?) {
        let configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = [.horizontal, .vertical]
        configuration.initialWorldMap = map
        floorArea = 0
        if map == nil { floorY = nil }
        view.session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
    }

    // MARK: - Projeto

    /// Medição livre: planta vazia no próprio sistema do ARKit.
    func openFree() {
        open(DrawnPlan(), aligned: true)
        clearTapes()
    }

    /// Abre uma planta existente, que ainda precisa ser encaixada no cômodo.
    func open(_ newPlan: DrawnPlan, aligned isAligned: Bool = false) {
        plan = newPlan
        undoStack = []
        canUndo = false
        selected = nil
        aligned = isAligned
        aligning = nil
        lastWall = nil
        canFlip = false
        alignment = PlanAlignment()
        tool = .none
        resetDraft()
        rebuild()
    }

    /// Recarrega a planta mudada no editor 2D, sem perder o encaixe.
    func refresh(_ newPlan: DrawnPlan) {
        guard newPlan != plan else { return }
        plan = newPlan
        undoStack = []
        canUndo = false
        selected = nil
        rebuild()
    }

    // MARK: - Encaixe

    func beginAligning(a: CGPoint, b: CGPoint) {
        aligning = Aligning(a: a, b: b)
        selected = nil
        tool = .none
        resetDraft()
        rebuild()
    }

    func cancelAligning() {
        aligning = nil
        resetDraft()
    }

    private func markCorner(_ p: CGPoint) {
        guard var step = aligning else { return }
        guard let first = step.firstCorner else {
            step.firstCorner = p
            aligning = step
            return
        }
        let measured = Double(hypot(p.x - first.x, p.y - first.y))
        guard measured > 0.3 else {
            notice = "Os dois cantos ficaram muito próximos. Aponte para o outro canto da parede e marque de novo."
            return
        }
        lastWall = (step.a, step.b, first, p)
        alignment = PlanAlignment(planA: step.a, planB: step.b, worldA: first, worldB: p)
        aligning = nil
        aligned = true
        canFlip = true
        if abs(measured - step.length) > max(0.1, step.length * 0.05) {
            notice = "A parede mede \(PlanFormat.meters(measured)) aqui e \(PlanFormat.meters(step.length)) na planta. "
                + "Confira se é a parede certa e se os cantos foram marcados no rodapé."
        }
        rebuild()
    }

    /// Troca os cantos: corrige quando a planta aparece do outro lado da parede.
    func flipAlignment() {
        guard let w = lastWall else { return }
        lastWall = (w.planA, w.planB, w.worldB, w.worldA)
        alignment = PlanAlignment(planA: w.planA, planB: w.planB, worldA: w.worldB, worldB: w.worldA)
        rebuild()
    }

    /// Plantas sem paredes não têm onde encaixar: o centro vai para o ponto mirado.
    func placeHere() {
        guard let p = floorAim else { return }
        let corners = plan.items.flatMap(\.corners)
        var center = CGPoint.zero
        if let minX = corners.map(\.x).min(), let maxX = corners.map(\.x).max(),
           let minY = corners.map(\.y).min(), let maxY = corners.map(\.y).max() {
            center = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
        }
        alignment = PlanAlignment(angle: 0, plan: center, world: p)
        aligned = true
        rebuild()
    }

    // MARK: - Medição

    func setTool(_ newTool: Tool) {
        tool = tool == newTool ? .none : newTool
        selected = nil
        resetDraft()
        rebuild()
    }

    /// Botão central: marca o ponto mirado.
    func mark() {
        if aligning != nil {
            if let p = floorAim { markCorner(p) }
            return
        }
        if tool == .box, draft.count == 3 { return finishBox(height: aimedHeight()) }
        guard let p = aim else { return }
        switch tool {
        case .none:
            break
        case .tape:
            draft.append(p)
            if draft.count == 2 {
                tapeNode.addChildNode(ARNodes.dimension(draft[0], draft[1], ARNodes.white))
                hasTapes = true
                resetDraft()
            }
        case .box:
            if draft.count == 1, simd_distance(draft[0], p) < 0.03 { return }
            draft.append(p)
        case .wall:
            markWall(p)
        }
    }

    /// Termina o retângulo sem altura (área no chão).
    func finishFlat() { finishBox(height: 0) }

    private func finishBox(height: Float) {
        guard let world = rectangle(draft) else { return resetDraft() }
        resetDraft()
        tool = .none
        edit { plan in
            var item = world
            item.center = alignment.toPlan(world.center)
            item.angle = world.angle - alignment.angle
            item.height = height < 0.03 ? 0.01 : Double(height)
            plan.items.append(item)
        }
        select(plan.items.count - 1)
    }

    /// Retângulo no chão (no mundo): os dois primeiros pontos dão um lado; o terceiro, a profundidade.
    private func rectangle(_ p: [SIMD3<Float>]) -> DrawnPlan.Item? {
        guard p.count >= 3 else { return nil }
        let dx = Double(p[1].x - p[0].x), dz = Double(p[1].z - p[0].z)
        let width = hypot(dx, dz)
        guard width > 0.02 else { return nil }
        let nx = -dz / width, nz = dx / width
        let depth = Double(p[2].x - p[1].x) * nx + Double(p[2].z - p[1].z) * nz
        guard abs(depth) > 0.02 else { return nil }
        return DrawnPlan.Item(category: "box",
                              center: CGPoint(x: Double(p[0].x + p[1].x) / 2 + nx * depth / 2,
                                              y: Double(p[0].z + p[1].z) / 2 + nz * depth / 2),
                              width: width, depth: abs(depth), height: 0.01, angle: atan2(dz, dx))
    }

    /// Altura mirada: onde o olhar cruza o plano vertical que passa pelo último ponto marcado.
    private func aimedHeight() -> Float {
        guard draft.count == 3, let floorY, let camera = view.pointOfView else { return 0 }
        let origin = camera.simdWorldPosition, direction = camera.simdWorldFront
        let normal = SIMD3(direction.x, 0, direction.z)
        let slope = simd_dot(direction, normal)
        guard slope > 1e-4 else { return 0 }
        let t = simd_dot(draft[2] - origin, normal) / slope
        guard t > 0 else { return 0 }
        return min(max(origin.y + direction.y * t - floorY, 0), 4)
    }

    /// Paredes em sequência. Fechar no primeiro canto (ou num canto existente) termina o contorno.
    private func markWall(_ p: SIMD3<Float>) {
        var point = alignment.toPlan(CGPoint(x: Double(p.x), y: Double(p.z)))
        let previous = draft.last.map { alignment.toPlan(CGPoint(x: Double($0.x), y: Double($0.z))) }
        let joints = plan.walls.flatMap { [$0.a, $0.b] }
        let snapped = joints.min { distance($0, point) < distance($1, point) }.flatMap { distance($0, point) < 0.15 ? $0 : nil }
        if let snapped { point = snapped }
        let world = alignment.toWorld(point)
        let corner = SIMD3(Float(world.x), p.y, Float(world.y))
        guard let previous else {
            draft = [corner]
            return
        }
        guard distance(previous, point) > 0.1 else { return }
        edit { plan in
            plan.walls.append(DrawnPlan.Wall(a: previous, b: point, height: plan.walls.first?.height ?? 2.6))
        }
        draft = snapped == nil ? [corner] : []
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> Double { Double(hypot(a.x - b.x, a.y - b.y)) }

    func resetDraft() {
        draft = []
        clear(draftNode)
        readout = nil
    }

    func clearTapes() {
        clear(tapeNode)
        hasTapes = false
    }

    private func clear(_ node: SCNNode) { node.childNodes.forEach { $0.removeFromParentNode() } }

    // MARK: - Móveis

    var selectedItem: DrawnPlan.Item? {
        guard let selected, plan.items.indices.contains(selected) else { return nil }
        return plan.items[selected]
    }

    func select(_ index: Int?) {
        selected = index
        rebuild()
    }

    /// Coloca o móvel no ponto mirado, de frente para quem está segurando o iPhone.
    func add(_ category: String) {
        guard let p = floorAim, let camera = view.pointOfView else {
            notice = "Aponte o centro da tela para o chão antes de colocar o móvel."
            return
        }
        let size = PlanCatalog.defaultSize(category)
        let front = camera.simdWorldFront
        // O fundo do móvel (-y na planta) aponta para longe da câmera.
        let world = atan2(Double(front.x), -Double(front.z))
        tool = .none
        resetDraft()
        edit { plan in
            plan.items.append(DrawnPlan.Item(category: category, center: alignment.toPlan(p),
                                             width: size.width, depth: size.depth, height: size.height,
                                             angle: world - alignment.angle,
                                             elevation: category == "television" ? 1.0 : nil))
        }
        select(plan.items.count - 1)
    }

    func duplicateSelected() {
        guard var copy = selectedItem else { return }
        copy.center = copy.point(copy.width + 0.05, 0)
        edit { $0.items.append(copy) }
        select(plan.items.count - 1)
    }

    func removeSelected() {
        guard let index = selected, plan.items.indices.contains(index) else { return }
        selected = nil
        edit { $0.items.remove(at: index) }
    }

    func updateSelected(_ item: DrawnPlan.Item) {
        guard let index = selected, plan.items.indices.contains(index) else { return }
        edit { $0.items[index] = item }
    }

    /// Giro pelo controle deslizante, em graus. Só grava quando o dedo solta.
    func turnSelected(to degrees: Double) {
        guard let index = selected, plan.items.indices.contains(index) else { return }
        if turnStart == nil { turnStart = (plan, plan.items[index].angle) }
        plan.items[index].angle = degrees * .pi / 180
        rebuild()
    }

    func endTurn() {
        guard let start = turnStart else { return }
        turnStart = nil
        commit(from: start.plan)
    }

    // MARK: - Alterações

    private func edit(_ change: (inout DrawnPlan) -> Void) {
        let before = plan
        var next = plan
        change(&next)
        plan = next
        commit(from: before)
    }

    private func commit(from before: DrawnPlan) {
        guard before != plan else { return }
        undoStack.append(before)
        if undoStack.count > 60 { undoStack.removeFirst() }
        canUndo = true
        canFlip = false
        rebuild()
        onChange?(plan)
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        plan = previous
        canUndo = !undoStack.isEmpty
        selected = nil
        resetDraft()
        rebuild()
        onChange?(plan)
    }

    // MARK: - Desenho

    private func rebuild() {
        clear(planNode)
        planNode.simdPosition = SIMD3(Float(alignment.tx), floorY ?? 0, Float(alignment.tz))
        planNode.simdOrientation = alignment.orientation
        if showWalls {
            // As paredes quase nunca mudam; refazê-las a cada arraste de móvel custaria caro.
            if wallsDrawn?.walls != plan.walls || wallsDrawn?.insets != plan.insets {
                wallsDrawn = plan
                wallsNode = ARNodes.walls(plan)
            }
            planNode.addChildNode(wallsNode)
        }
        for (i, item) in plan.items.enumerated() {
            planNode.addChildNode(ARNodes.furniture(item, name: "item:\(i)", selected: i == selected,
                                                    dimensions: showDimensions))
        }
        if let selected, plan.items.indices.contains(selected) {
            let y = Float(plan.items[selected].base) + 0.01
            for gap in Clearance.around(selected, in: plan) {
                planNode.addChildNode(ARNodes.dimension(SIMD3(Float(gap.from.x), y, Float(gap.from.y)),
                                                        SIMD3(Float(gap.to.x), y, Float(gap.to.y)), ARNodes.blue))
            }
        }
        updateVisibility()
    }

    private func updateVisibility() {
        planNode.isHidden = !aligned || floorY == nil || relocalizing
        tapeNode.isHidden = relocalizing
    }

    /// Prévia da medição, refeita a cada quadro com o ponto mirado.
    private func updateDraft() {
        clear(draftNode)
        var text: String?
        if let step = aligning {
            if let first = step.firstCorner, let floorY {
                let a = SIMD3(Float(first.x), floorY, Float(first.y))
                draftNode.addChildNode(ARNodes.dot(a, ARNodes.orange))
                if let p = floorAim {
                    let b = SIMD3(Float(p.x), floorY, Float(p.y))
                    draftNode.addChildNode(ARNodes.dimension(a, b, ARNodes.orange))
                    text = PlanFormat.meters(Double(simd_distance(a, b)))
                }
            }
        } else if let last = draft.last {
            for p in draft { draftNode.addChildNode(ARNodes.dot(p, ARNodes.orange)) }
            if tool == .box, draft.count >= 2 {
                let points = draft.count == 2 ? draft + [aim].compactMap { $0 } : draft
                if var item = rectangle(points), let floorY {
                    if draft.count == 3 { item.height = max(Double(aimedHeight()), 0.01) }
                    let node = ARNodes.furniture(item, name: "previa", selected: true, dimensions: true)
                    node.simdPosition.y += floorY
                    draftNode.addChildNode(node)
                    text = Self.sizeText(item)
                }
            } else if let aim {
                draftNode.addChildNode(ARNodes.dimension(last, aim, ARNodes.orange))
                text = PlanFormat.meters(Double(simd_distance(last, aim)))
            }
        }
        if readout != text { readout = text }
    }

    static func sizeText(_ item: DrawnPlan.Item) -> String {
        let base = PlanFormat.meters(item.width) + " × " + PlanFormat.meters(item.depth)
        return item.height < 0.03 ? base : base + " × " + PlanFormat.meters(item.height)
    }

    // MARK: - Mira

    private var floorAim: CGPoint? {
        floorPoint(at: CGPoint(x: view.bounds.midX, y: view.bounds.midY), height: 0)
    }

    /// Onde o toque encontra o plano do chão (ou da base do móvel), mesmo com objetos na frente.
    private func floorPoint(at point: CGPoint, height: Float) -> CGPoint? {
        guard let floorY, view.bounds.width > 0 else { return nil }
        let near = view.unprojectPoint(SCNVector3(Float(point.x), Float(point.y), 0))
        let far = view.unprojectPoint(SCNVector3(Float(point.x), Float(point.y), 1))
        let origin = SIMD3<Float>(near.x, near.y, near.z)
        let direction = simd_normalize(SIMD3<Float>(far.x, far.y, far.z) - origin)
        let y = floorY + height
        guard abs(direction.y) > 0.02 else { return nil }
        let t = (y - origin.y) / direction.y
        guard t > 0, t < 12 else { return nil }
        let hit = origin + direction * t
        return CGPoint(x: Double(hit.x), y: Double(hit.z))
    }

    /// A trena mede em qualquer superfície; as outras ferramentas, sempre no chão.
    private func updateAim() {
        if tool == .tape, aligning == nil {
            let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            aim = nil
            for target in [ARRaycastQuery.Target.existingPlaneGeometry, .estimatedPlane] {
                if let query = view.raycastQuery(from: center, allowing: target, alignment: .any),
                   let hit = view.session.raycast(query).first {
                    let c = hit.worldTransform.columns.3
                    aim = SIMD3(c.x, c.y, c.z)
                    break
                }
            }
        } else if let p = floorAim, let floorY {
            aim = SIMD3(Float(p.x), floorY, Float(p.y))
        } else {
            aim = nil
        }
        // Ao definir a altura, mira-se na parede: não precisa haver chão no centro da tela.
        let ready = aim != nil || (tool == .box && draft.count == 3)
        if aimReady != ready { aimReady = ready }
    }

    // MARK: - Gestos

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        guard tool == .none, aligning == nil else { return }
        select(item(at: gesture.location(in: view)))
    }

    private func item(at point: CGPoint) -> Int? {
        guard !planNode.isHidden else { return nil }
        let hits = view.hitTest(point, options: [.searchMode: SCNHitTestSearchMode.all.rawValue, .rootNode: planNode])
        for hit in hits {
            var node: SCNNode? = hit.node
            while let current = node {
                if let name = current.name, name.hasPrefix("item:"), let index = Int(name.dropFirst(5)) { return index }
                node = current.parent
            }
        }
        return nil
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        let location = gesture.location(in: view)
        switch gesture.state {
        case .began:
            guard tool == .none, aligning == nil else { return }
            let shift = gesture.translation(in: view)
            let start = CGPoint(x: location.x - shift.x, y: location.y - shift.y)
            guard let index = item(at: start) else { return }
            if selected != index { select(index) }
            guard let p = floorPoint(at: start, height: Float(plan.items[index].base)) else { return }
            let grabbed = alignment.toPlan(p), center = plan.items[index].center
            dragOffset = CGPoint(x: center.x - grabbed.x, y: center.y - grabbed.y)
            dragStart = plan
        case .changed:
            guard dragStart != nil, let index = selected, plan.items.indices.contains(index),
                  let p = floorPoint(at: location, height: Float(plan.items[index].base)) else { return }
            let target = alignment.toPlan(p)
            plan.items[index].center = CGPoint(x: target.x + dragOffset.x, y: target.y + dragOffset.y)
            rebuild()
        case .ended, .cancelled, .failed:
            guard let before = dragStart else { return }
            dragStart = nil
            commit(from: before)
        default:
            break
        }
    }

    @objc private func rotated(_ gesture: UIRotationGestureRecognizer) {
        switch gesture.state {
        case .began:
            guard tool == .none, aligning == nil, dragStart == nil, let item = selectedItem else { return }
            turnStart = (plan, item.angle)
        case .changed:
            guard let start = turnStart, let index = selected, plan.items.indices.contains(index) else { return }
            plan.items[index].angle = start.angle + Double(gesture.rotation)
            rebuild()
        case .ended, .cancelled, .failed:
            endTurn()
        default:
            break
        }
    }

    // MARK: - Quadros

    private func frameUpdated(_ camera: ARCamera) {
        updateTracking(camera.trackingState)
        updateAim()
        updateDraft()
        // Etiquetas com tamanho quase constante na tela.
        let eye = SIMD3(camera.transform.columns.3.x, camera.transform.columns.3.y, camera.transform.columns.3.z)
        for root in [planNode, tapeNode, draftNode] where !root.isHidden {
            root.enumerateChildNodes { node, _ in
                guard node.name == ARNodes.labelName else { return }
                let size = min(max(simd_distance(eye, node.simdWorldPosition) * 0.028, 0.012), 0.16)
                node.simdScale = SIMD3(repeating: size)
            }
        }
    }

    private func updateTracking(_ state: ARCamera.TrackingState) {
        var text: String?
        var lost = false
        switch state {
        case .normal:
            if floorY == nil { text = "Aponte para o chão e mova o iPhone devagar." }
        case .notAvailable:
            text = "Iniciando a câmera…"
        case .limited(let reason):
            switch reason {
            case .initializing: text = "Mova o iPhone devagar para começar."
            case .excessiveMotion: text = "Mova mais devagar."
            case .insufficientFeatures: text = "Pouca luz ou superfície lisa demais. Aponte para uma área com mais detalhes."
            case .relocalizing:
                text = "Aponte para onde você estava medindo, para reencontrar o lugar."
                lost = true
            @unknown default: text = "Rastreamento limitado."
            }
        }
        if status != text { status = text }
        if relocalizing != lost {
            relocalizing = lost
            updateVisibility()
        }
    }

    /// O chão é o maior plano classificado como piso; sem classificação, o plano horizontal mais baixo.
    private func updateFloor(_ anchors: [ARAnchor]) {
        for case let plane as ARPlaneAnchor in anchors where plane.alignment == .horizontal {
            let y = (plane.transform * SIMD4<Float>(plane.center, 1)).y
            let area = plane.planeExtent.width * plane.planeExtent.height
            if case .floor = plane.classification {
                guard area >= floorArea else { continue }
                floorArea = area
                moveFloor(to: y)
            } else if floorArea == 0, area > 0.15, y < (floorY ?? .infinity) {
                moveFloor(to: y)
            }
        }
    }

    private func moveFloor(to y: Float) {
        guard floorY.map({ abs($0 - y) > 0.002 }) ?? true else { return }
        floorY = y
        planNode.simdPosition.y = y
        updateVisibility()
    }
}

// O ARKit chama o delegate na fila principal (delegateQueue é nil).
extension ARMeasureController: ARSessionDelegate {
    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let camera = frame.camera
        MainActor.assumeIsolated { frameUpdated(camera) }
    }

    nonisolated func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        MainActor.assumeIsolated { updateFloor(anchors) }
    }

    nonisolated func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        MainActor.assumeIsolated { updateFloor(anchors) }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        let text = error.localizedDescription
        MainActor.assumeIsolated { notice = "A câmera parou: \(text)" }
    }

    nonisolated func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool { true }
}
