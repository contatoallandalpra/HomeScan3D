import ARKit
import Combine
import SceneKit
import simd

/// O que muda muitas vezes por segundo. Fica separado para redesenhar só a etiqueta e o
/// controle de giro, e não a tela inteira.
@MainActor
final class ARLiveInfo: ObservableObject {
    @Published fileprivate(set) var text: String?
    /// Graus em relação à parede de referência (0 = paralelo a ela).
    @Published fileprivate(set) var degrees: Double = 0
    @Published fileprivate(set) var snapped = false
}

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
    @Published private(set) var status: String?
    @Published private(set) var relocalizing = false
    @Published private(set) var hasTapes = false
    /// Já puxou uma alça alguma vez: a dica não precisa mais aparecer.
    @Published private(set) var knowsResize = UserDefaults.standard.bool(forKey: "arKnowsResize")
    @Published var notice: String?
    @Published var showWalls = true { didSet { rebuild() } }
    @Published var showDimensions = false { didSet { rebuild() } }

    /// Chamado a cada alteração concluída, para gravar no projeto aberto.
    var onChange: ((DrawnPlan) -> Void)?

    let live = ARLiveInfo()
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

    /// Móvel sendo arrastado ou girado. A planta só muda quando os dedos soltam.
    private var moving: (index: Int, item: DrawnPlan.Item)?
    private var dragOffset: CGPoint?
    private var turnBase: Double?
    /// Lado sendo puxado: o móvel como estava, a linha do puxão no mundo e onde o dedo começou nela.
    private var resizing: (handle: ResizeHandle, item: DrawnPlan.Item, origin: SIMD3<Float>, axis: SIMD3<Float>,
                           start: Float, wall: Double?)?
    private var touchingWall = false
    private var itemNodes: [SCNNode] = []
    private let gapsNode = SCNNode()
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    /// Paredes que o ARKit enxerga: direção no mundo e tamanho.
    private var realWalls: [UUID: (angle: Double, area: Float)] = [:]

    /// Textos da prévia, trocados no máximo umas 12 vezes por segundo (cada texto novo vira uma imagem).
    private var heldTexts: [String] = []
    private var textTime: TimeInterval = 0
    private var draftKey: [Float] = []
    private var textPending = false

    override init() {
        super.init()
        view.scene = SCNScene()
        view.autoenablesDefaultLighting = false
        view.automaticallyUpdatesLighting = false
        view.preferredFramesPerSecond = 60
        view.antialiasingMode = .multisampling2X
        view.session.delegate = self
        for node in [planNode, tapeNode, draftNode] { view.scene.rootNode.addChildNode(node) }
        planNode.isHidden = true

        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
        pan.delegate = self
        let turn = UIRotationGestureRecognizer(target: self, action: #selector(rotated))
        turn.delegate = self
        view.addGestureRecognizer(turn)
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
        realWalls = [:]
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
                + "Confira se é a parede certa e se a mira estava bem na quina."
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
            if let aim { markCorner(CGPoint(x: Double(aim.x), y: Double(aim.z))) }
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
        draftKey = []
        heldTexts = []
        if live.text != nil { live.text = nil }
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
    func add(_ category: String, width: Double, depth: Double, height: Double, elevation: Double?) {
        guard let p = floorAim, let camera = view.pointOfView else {
            notice = "Aponte o centro da tela para o chão antes de colocar o móvel."
            return
        }
        let front = camera.simdWorldFront
        // O fundo do móvel (-y na planta) aponta para longe da câmera.
        // Se houver uma parede por perto, já entra alinhado com ela.
        let facing = atan2(Double(front.x), -Double(front.z)) - alignment.angle
        let angle = squared(facing, to: references(excluding: nil))
        tool = .none
        resetDraft()
        edit { plan in
            plan.items.append(DrawnPlan.Item(category: category, center: alignment.toPlan(p),
                                             width: width, depth: depth, height: height,
                                             angle: angle, elevation: elevation))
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

    // MARK: - Giro

    /// Direções com que vale a pena alinhar, da mais para a menos confiável (na planta).
    private func references(excluding index: Int?) -> [Double] {
        let planned = plan.walls.filter { $0.length > 0.3 }.sorted { $0.length > $1.length }
            .map { atan2(Double($0.b.y - $0.a.y), Double($0.b.x - $0.a.x)) }
        let seen = realWalls.values.filter { $0.area > 0.3 }.sorted { $0.area > $1.area }.map { $0.angle - alignment.angle }
        let others = plan.items.enumerated().filter { $0.offset != index }.map(\.element.angle)
        return planned + seen + others
    }

    /// Ângulo reto mais próximo de `angle` em relação à referência.
    private func rightAngle(near angle: Double, to reference: Double) -> Double {
        reference + ((angle - reference) / (.pi / 2)).rounded() * (.pi / 2)
    }

    private func squared(_ angle: Double, to references: [Double]) -> Double {
        references.first.map { rightAngle(near: angle, to: $0) } ?? angle
    }

    /// Ímã: perto de um alinhamento (4°), gruda nele.
    private func magnet(_ angle: Double, excluding index: Int) -> Double {
        let near = references(excluding: index).map { rightAngle(near: angle, to: $0) }
            .min { abs($0 - angle) < abs($1 - angle) }
        guard let near, abs(near - angle) < 4 * .pi / 180 else { return angle }
        return near
    }

    private func showAngle(of item: DrawnPlan.Item) {
        let reference = references(excluding: selected).first ?? 0
        var degrees = (item.angle - reference) * 180 / .pi
        degrees -= (degrees / 360).rounded() * 360
        let straight = abs(degrees / 90 - (degrees / 90).rounded()) * 90 < 0.05
        if abs(live.degrees - degrees) > 0.01 { live.degrees = degrees }
        if live.snapped != straight { live.snapped = straight }
    }

    private func beginMoving() -> Bool {
        if moving != nil { return true }
        guard let index = selected, plan.items.indices.contains(index) else { return false }
        moving = (index, plan.items[index])
        return true
    }

    /// Grava quando nenhum dedo está mais arrastando nem girando.
    private func endMoving() {
        guard dragOffset == nil, turnBase == nil, resizing == nil, let moved = moving else { return }
        moving = nil
        guard plan.items.indices.contains(moved.index), plan.items[moved.index] != moved.item else { return }
        edit { $0.items[moved.index] = moved.item }
    }

    /// Gira o móvel selecionado, em graus a partir de onde estava quando o gesto começou.
    func turn(by degrees: Double) {
        guard beginMoving(), let current = moving else { return }
        let base = turnBase ?? current.item.angle
        turnBase = base
        let before = live.snapped
        moving?.item.angle = magnet(base + degrees * .pi / 180, excluding: current.index)
        showMoving()
        if live.snapped && !before { haptic.impactOccurred() }
    }

    func endTurn() {
        turnBase = nil
        endMoving()
    }

    func turnQuarter() {
        guard var item = selectedItem else { return }
        item.angle += .pi / 2
        updateSelected(item)
    }

    /// Endireita em relação à parede mais longa.
    func straighten() {
        guard var item = selectedItem else { return }
        let walls = references(excluding: selected)
        guard !walls.isEmpty else {
            notice = "Ainda não vi nenhuma parede. Aponte para uma por um instante e tente de novo."
            return
        }
        item.angle = squared(item.angle, to: walls)
        updateSelected(item)
    }

    // MARK: - Tamanho

    /// Alça do móvel selecionado sob o dedo.
    private func handle(at point: CGPoint) -> ResizeHandle? {
        guard !planNode.isHidden, let item = selectedItem else { return nil }
        let size = Self.size(of: item)
        func onScreen(_ local: SIMD3<Float>) -> CGPoint? {
            let p = view.projectPoint(SCNVector3(worldPoint(local, of: item)))
            return p.z > 0 && p.z < 1 ? CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)) : nil
        }
        guard let middle = onScreen(SIMD3(0, size.y / 2, 0)) else { return nil }
        var best: (handle: ResizeHandle, distance: CGFloat)?
        for handle in ResizeHandle.allCases {
            guard let p = onScreen(handle.local(size)) else { continue }
            let distance = hypot(p.x - point.x, p.y - point.y)
            // Em móvel pequeno na tela a área de toque encolhe, para sobrar meio por onde arrastar.
            let reach = min(34, max(14, hypot(p.x - middle.x, p.y - middle.y) * 0.6))
            if distance < reach, distance < best?.distance ?? .infinity { best = (handle, distance) }
        }
        return best?.handle
    }

    private static func size(of item: DrawnPlan.Item) -> SIMD3<Float> {
        SIMD3(Float(item.width), Float(item.height), Float(item.depth))
    }

    private func worldPoint(_ local: SIMD3<Float>, of item: DrawnPlan.Item) -> SIMD3<Float> {
        let p = item.point(Double(local.x), Double(local.z))
        return planNode.simdConvertPosition(SIMD3(Float(p.x), Float(item.base) + local.y, Float(p.y)), to: nil)
    }

    private func beginResize(_ handle: ResizeHandle, at point: CGPoint) -> Bool {
        guard let index = selected, let item = selectedItem else { return false }
        let local = handle.local(Self.size(of: item))
        let origin = worldPoint(local, of: item)
        let axis = simd_normalize(worldPoint(local + handle.direction, of: item) - origin)
        guard let start = position(along: axis, from: origin, at: point), beginMoving() else { return false }
        // Espaço livre desse lado, para encostar certinho na parede ou no móvel vizinho.
        let side = item.point(Double(local.x), Double(local.z))
        let wall = handle == .top ? nil : Clearance.around(index, in: plan)
            .first { hypot($0.from.x - side.x, $0.from.y - side.y) < 0.001 }?.distance
        resizing = (handle, item, origin, axis, start, wall)
        touchingWall = false
        return true
    }

    private func resize(at point: CGPoint) {
        guard let r = resizing, let now = position(along: r.axis, from: r.origin, at: point) else { return }
        var amount = Double(now - r.start)
        let touching = r.wall.map { abs($0 - amount) < 0.03 } ?? false
        if touching, let wall = r.wall { amount = wall }
        var item = r.handle.resized(r.item, by: amount)
        item.angle = moving?.item.angle ?? item.angle
        guard item != moving?.item else { return }
        moving?.item = item
        if touching && !touchingWall { haptic.impactOccurred() }
        touchingWall = touching
        showMoving(resized: true)
        live.text = Self.sizeText(item)
    }

    /// Quanto o dedo andou ao longo da linha: o ponto dela mais próximo do raio que sai do toque.
    private func position(along axis: SIMD3<Float>, from origin: SIMD3<Float>, at point: CGPoint) -> Float? {
        guard let ray = self.ray(at: point) else { return nil }
        let w = origin - ray.origin
        let b = simd_dot(axis, ray.direction)
        let spread = 1 - b * b
        // Olhando quase na direção da linha, um milímetro na tela viraria metros.
        guard spread > 0.03 else { return nil }
        return (b * simd_dot(ray.direction, w) - simd_dot(axis, w)) / spread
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
        moving = nil
        dragOffset = nil
        turnBase = nil
        resizing = nil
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
        itemNodes = plan.items.enumerated().map { i, item in
            ARNodes.furniture(item, name: "item:\(i)", selected: i == selected, dimensions: showDimensions)
        }
        itemNodes.forEach(planNode.addChildNode)
        planNode.addChildNode(gapsNode)
        updateGaps(in: plan)
        if let item = selectedItem { showAngle(of: item) }
        updateVisibility()
    }

    /// Distâncias livres em volta do móvel selecionado.
    private func updateGaps(in plan: DrawnPlan) {
        clear(gapsNode)
        guard let selected, plan.items.indices.contains(selected) else { return }
        let y = Float(plan.items[selected].base) + 0.01
        for gap in Clearance.around(selected, in: plan) {
            gapsNode.addChildNode(ARNodes.dimension(SIMD3(Float(gap.from.x), y, Float(gap.from.y)),
                                                    SIMD3(Float(gap.to.x), y, Float(gap.to.y)), ARNodes.blue))
        }
    }

    /// Mostra o móvel no lugar novo sem refazer a cena.
    private func showMoving(resized: Bool = false) {
        guard let moving, itemNodes.indices.contains(moving.index) else { return }
        let item = moving.item
        if resized {
            itemNodes[moving.index].removeFromParentNode()
            itemNodes[moving.index] = ARNodes.furniture(item, name: "item:\(moving.index)", selected: true, dimensions: true)
            planNode.addChildNode(itemNodes[moving.index])
        }
        let node = itemNodes[moving.index]
        node.simdPosition = SIMD3(Float(item.center.x), Float(item.base), Float(item.center.y))
        node.simdOrientation = simd_quatf(angle: Float(-item.angle), axis: SIMD3(0, 1, 0))
        var preview = plan
        preview.items[moving.index] = item
        updateGaps(in: preview)
        showAngle(of: item)
    }

    private func updateVisibility() {
        planNode.isHidden = !aligned || floorY == nil || relocalizing
        tapeNode.isHidden = relocalizing
    }

    /// Prévia da medição, refeita a cada quadro com o ponto mirado.
    private func updateDraft(at time: TimeInterval) {
        // Mira parada: nada a refazer.
        let height = tool == .box && draft.count == 3 ? aimedHeight() : 0
        let target: SIMD3<Float> = aim ?? SIMD3(repeating: 1000)
        let floor: Float = floorY ?? 1000
        var key: [Float] = [target.x, target.y, target.z, height, floor].map { ($0 * 500).rounded() }
        key.append(Float(draft.count))
        if let aligning { key.append(aligning.firstCorner == nil ? 1 : 2) }
        let fresh = time - textTime > 0.08
        guard key != draftKey || (fresh && textPending) else { return }
        draftKey = key
        textPending = !fresh
        if fresh { textTime = time }
        func held(_ i: Int, _ value: Double) -> String {
            if i >= heldTexts.count { heldTexts.append(PlanFormat.meters(value)) }
            else if fresh { heldTexts[i] = PlanFormat.meters(value) }
            return heldTexts[i]
        }

        clear(draftNode)
        var text: String?
        if let step = aligning {
            // Linhas verticais: dá para ver se cada uma cai mesmo sobre a quina, do chão ao teto.
            let wallHeight = Float(plan.walls.map(\.height).max() ?? 2.6)
            func pole(_ x: Float, _ z: Float, from y: Float) {
                draftNode.addChildNode(ARNodes.line(SIMD3(x, y, z), SIMD3(x, y + wallHeight, z), width: 0.01, ARNodes.orange))
            }
            if let floorY, let first = step.firstCorner { pole(Float(first.x), Float(first.y), from: floorY) }
            if let aim {
                draftNode.addChildNode(ARNodes.dot(aim, ARNodes.orange))
                if let floorY { pole(aim.x, aim.z, from: floorY) }
                if let first = step.firstCorner {
                    let a = SIMD3(Float(first.x), aim.y, Float(first.y))
                    text = held(0, Double(simd_distance(a, aim)))
                    draftNode.addChildNode(ARNodes.dimension(a, aim, ARNodes.orange, text: text))
                }
            }
        } else if let last = draft.last {
            for p in draft { draftNode.addChildNode(ARNodes.dot(p, ARNodes.orange)) }
            if tool == .box, draft.count >= 2 {
                let points = draft.count == 2 ? draft + [aim].compactMap { $0 } : draft
                if var item = rectangle(points), let floorY {
                    if draft.count == 3 { item.height = max(Double(height), 0.01) }
                    let texts = [held(0, item.width), held(1, item.depth), held(2, item.height)]
                    let node = ARNodes.preview(item, texts: texts)
                    node.simdPosition.y += floorY
                    draftNode.addChildNode(node)
                    text = texts.prefix(item.height < 0.03 ? 2 : 3).joined(separator: " × ")
                }
            } else if let aim {
                text = held(0, Double(simd_distance(last, aim)))
                draftNode.addChildNode(ARNodes.dimension(last, aim, ARNodes.orange, text: text))
            }
        }
        // Enquanto se puxa um lado, a etiqueta é do tamanho do móvel.
        if resizing == nil, live.text != text { live.text = text }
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
        guard let floorY, let (origin, direction) = self.ray(at: point) else { return nil }
        let y = floorY + height
        guard abs(direction.y) > 0.02 else { return nil }
        let t = (y - origin.y) / direction.y
        guard t > 0, t < 12 else { return nil }
        let hit = origin + direction * t
        return CGPoint(x: Double(hit.x), y: Double(hit.z))
    }

    /// Raio que sai da câmera e passa pelo ponto da tela.
    private func ray(at point: CGPoint) -> (origin: SIMD3<Float>, direction: SIMD3<Float>)? {
        guard view.bounds.width > 0 else { return nil }
        let near = view.unprojectPoint(SCNVector3(Float(point.x), Float(point.y), 0))
        let far = view.unprojectPoint(SCNVector3(Float(point.x), Float(point.y), 1))
        let origin = SIMD3<Float>(near.x, near.y, near.z)
        return (origin, simd_normalize(SIMD3<Float>(far.x, far.y, far.z) - origin))
    }

    /// A trena e o encaixe usam qualquer superfície; as outras ferramentas, sempre o chão.
    /// No encaixe só importa a posição vista de cima, então o canto pode ser mirado acima dos móveis.
    private func updateAim() {
        if tool == .tape || aligning != nil {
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
            if let handle = self.handle(at: start), beginResize(handle, at: start) { return }
            guard let index = item(at: start) else { return }
            if selected != index { select(index) }
            guard let p = floorPoint(at: start, height: Float(plan.items[index].base)), beginMoving() else { return }
            let grabbed = alignment.toPlan(p), center = moving?.item.center ?? .zero
            dragOffset = CGPoint(x: center.x - grabbed.x, y: center.y - grabbed.y)
        case .changed:
            if resizing != nil { return resize(at: location) }
            guard let dragOffset, let item = moving?.item,
                  let p = floorPoint(at: location, height: Float(item.base)) else { return }
            let target = alignment.toPlan(p)
            moving?.item.center = CGPoint(x: target.x + dragOffset.x, y: target.y + dragOffset.y)
            showMoving()
        case .ended, .cancelled, .failed:
            if resizing != nil {
                resizing = nil
                live.text = nil
                if !knowsResize {
                    knowsResize = true
                    UserDefaults.standard.set(true, forKey: "arKnowsResize")
                }
                return endMoving()
            }
            guard dragOffset != nil else { return }
            dragOffset = nil
            endMoving()
        default:
            break
        }
    }

    @objc private func rotated(_ gesture: UIRotationGestureRecognizer) {
        switch gesture.state {
        case .began, .changed:
            guard tool == .none, aligning == nil, selected != nil, resizing == nil else { return }
            turn(by: Double(gesture.rotation) * 180 / .pi)
        case .ended, .cancelled, .failed:
            guard turnBase != nil else { return }
            endTurn()
        default:
            break
        }
    }

    // MARK: - Quadros

    private func frameUpdated(_ camera: ARCamera, at time: TimeInterval) {
        updateTracking(camera.trackingState)
        updateAim()
        updateDraft(at: time)
        // Etiquetas com tamanho quase constante na tela.
        let eye = SIMD3(camera.transform.columns.3.x, camera.transform.columns.3.y, camera.transform.columns.3.z)
        for root in [planNode, tapeNode, draftNode] where !root.isHidden {
            root.enumerateChildNodes { node, _ in
                if node.name == ARNodes.handleName {
                    let size = min(max(simd_distance(eye, node.simdWorldPosition) * 0.016, 0.006), 0.08)
                    node.simdScale = SIMD3(repeating: size)
                    return
                }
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
        for case let plane as ARPlaneAnchor in anchors where plane.alignment == .vertical {
            let normal = plane.transform.columns.1
            realWalls[plane.identifier] = (atan2(Double(normal.z), Double(normal.x)),
                                           plane.planeExtent.width * plane.planeExtent.height)
        }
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
        let camera = frame.camera, time = frame.timestamp
        MainActor.assumeIsolated { frameUpdated(camera, at: time) }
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

// Girar com dois dedos começa quase sempre com um dedo já arrastando: os dois gestos valem juntos.
extension ARMeasureController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gesture: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
