import SwiftUI

/// Ferramenta ativa na planta.
enum PlanTool: Equatable {
    case view, furniture, walls, drawWall
}

/// Parede ou vão (porta/janela) selecionado na edição de paredes.
enum WallSelection: Equatable {
    case wall(UUID)
    case inset(UUID)
}

/// Planta 2D com pan/zoom e edição: móveis (mover), paredes (mover cantos e paredes,
/// arrastar portas/janelas) e desenho de paredes novas.
struct InteractivePlanView: View {
    let plan: FloorPlan
    @Binding var edits: PlanEdits
    @Binding var selected: Int?
    @Binding var drawn: DrawnPlan?
    @Binding var wallSelection: WallSelection?
    let tool: PlanTool
    let showFurniture: Bool
    let showMeasures: Bool
    /// Chamado quando um ajuste de móvel termina (para salvar).
    var onCommit: () -> Void = {}
    /// Chamado quando um ajuste de parede termina (para salvar e refazer o 3D).
    var onDrawnCommit: () -> Void = {}

    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1
    @State private var drag: DragMode?
    /// Enquadramento congelado durante um arraste, para a planta não "pular".
    @State private var frozenBounds: CGRect?

    /// Ponta de parede: id da parede e se é o ponto a (true) ou b (false).
    private struct EndRef: Equatable {
        let wall: UUID
        let isA: Bool
    }

    private enum DragMode {
        case pan(start: CGSize)
        case object(id: Int, start: CGPoint)
        case joint(refs: [EndRef], origin: CGPoint)
        case wall(aRefs: [EndRef], bRefs: [EndRef], a0: CGPoint, b0: CGPoint)
        case inset(id: UUID)
        case newWall(id: UUID, start: CGPoint)
    }

    private var editingWalls: Bool { tool == .walls || tool == .drawWall }

    /// Área enquadrada: a planta, com folga mínima para desenhar quando está vazia ou pequena.
    private var displayBounds: CGRect {
        let b = plan.bounds
        guard drawn != nil else { return b }
        if b.isNull { return CGRect(x: -0.5, y: -0.5, width: 6, height: 6) }
        let w = max(b.width, 4), h = max(b.height, 4)
        return CGRect(x: b.midX - w / 2, y: b.midY - h / 2, width: w, height: h).insetBy(dx: -0.4, dy: -0.4)
    }

    var body: some View {
        GeometryReader { geo in
            let t = PlanTransform(bounds: frozenBounds ?? displayBounds, size: geo.size, padding: 28, zoom: zoom * pinch, pan: pan)
            Canvas { context, size in
                FloorPlanRenderer(plan: plan, style: .dark, transform: t,
                                  showObjects: showFurniture, showMeasures: showMeasures || editingWalls,
                                  selected: tool == .furniture || tool == .view ? selected : nil)
                    .draw(in: &context, size: size)
                if editingWalls, let drawn { drawWallOverlay(drawn, t, in: &context) }
            }
            .contentShape(Rectangle())
            .gesture(dragGesture(t))
            .simultaneousGesture(magnify)
            .simultaneousGesture(
                SpatialTapGesture(count: 2).onEnded { _ in
                    withAnimation(.snappy) { zoom = 1; pan = .zero }
                }
            )
            .simultaneousGesture(
                SpatialTapGesture().onEnded { value in tap(value.location, t) }
            )
        }
        .clipped()
    }

    // MARK: - Gestos

    private var magnify: some Gesture {
        MagnifyGesture()
            .updating($pinch) { value, state, _ in state = value.magnification }
            .onEnded { value in zoom = min(max(zoom * value.magnification, 0.5), 8) }
    }

    private func tap(_ location: CGPoint, _ t: PlanTransform) {
        switch tool {
        case .view, .furniture:
            selected = showFurniture ? hitObject(location, t) : nil
        case .walls:
            wallSelection = hitWallItem(location, t)
        case .drawWall:
            break
        }
    }

    private func dragGesture(_ t: PlanTransform) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                if drag == nil {
                    frozenBounds = displayBounds
                    drag = beginDrag(at: value.startLocation, t)
                }
                let delta = CGPoint(x: value.translation.width / t.scale, y: value.translation.height / t.scale)
                switch drag {
                case .pan(let start)?:
                    pan = CGSize(width: start.width + value.translation.width,
                                 height: start.height + value.translation.height)
                case .object(let id, let start)?:
                    edits.offsets[id] = CGPoint(x: start.x + delta.x, y: start.y + delta.y)
                case .joint(let refs, let origin)?:
                    let target = snapJoint(CGPoint(x: origin.x + delta.x, y: origin.y + delta.y), refs: refs, t)
                    setEnds(refs, to: target)
                case .wall(let aRefs, let bRefs, let a0, let b0)?:
                    let d = CGPoint(x: Self.grid(delta.x), y: Self.grid(delta.y))
                    setEnds(aRefs, to: CGPoint(x: a0.x + d.x, y: a0.y + d.y))
                    setEnds(bRefs, to: CGPoint(x: b0.x + d.x, y: b0.y + d.y))
                case .inset(let id)?:
                    moveInset(id, toward: t.toPlan(value.location))
                case .newWall(let id, let start)?:
                    var p = snapPoint(t.toPlan(value.location), excluding: [], t)
                    if abs(p.x - start.x) < 0.1 { p.x = start.x }
                    if abs(p.y - start.y) < 0.1 { p.y = start.y }
                    setEnds([EndRef(wall: id, isA: false)], to: p)
                case nil:
                    break
                }
            }
            .onEnded { _ in
                switch drag {
                case .object?:
                    onCommit()
                case .newWall(let id, _)?:
                    if let w = drawn?.wall(id), w.length < 0.2 {
                        drawn?.removeWall(id)
                    } else {
                        wallSelection = .wall(id)
                    }
                    onDrawnCommit()
                case .joint?, .wall?, .inset?:
                    drawn?.clampInsets()
                    onDrawnCommit()
                default:
                    break
                }
                drag = nil
                frozenBounds = nil
            }
    }

    private func beginDrag(at location: CGPoint, _ t: PlanTransform) -> DragMode {
        switch tool {
        case .furniture:
            if showFurniture, let id = hitObject(location, t) {
                selected = id
                return .object(id: id, start: edits.offsets[id] ?? .zero)
            }
        case .walls:
            guard let drawn else { break }
            // 1. Canto (ponta de parede)
            if let corner = nearestJoint(location, t, maxDistance: 24) {
                return .joint(refs: ends(at: corner), origin: corner)
            }
            // 2. Porta/janela
            if case .inset(let id)? = hitWallItem(location, t, insetsOnly: true) {
                wallSelection = .inset(id)
                return .inset(id: id)
            }
            // 3. Parede inteira
            if case .wall(let id)? = hitWallItem(location, t), let w = drawn.wall(id) {
                wallSelection = .wall(id)
                return .wall(aRefs: ends(at: w.a), bRefs: ends(at: w.b), a0: w.a, b0: w.b)
            }
        case .drawWall:
            guard let current = drawn else { break }
            let start = snapPoint(t.toPlan(location), excluding: [], t)
            let wall = DrawnPlan.Wall(a: start, b: start, height: current.walls.first?.height ?? 2.6)
            drawn?.walls.append(wall)
            return .newWall(id: wall.id, start: start)
        case .view:
            break
        }
        return .pan(start: pan)
    }

    // MARK: - Paredes

    private static func grid(_ v: CGFloat) -> CGFloat { (v / 0.05).rounded() * 0.05 }

    private var joints: [CGPoint] {
        var result: [CGPoint] = []
        for w in drawn?.walls ?? [] {
            for p in [w.a, w.b] where !result.contains(where: { hypot($0.x - p.x, $0.y - p.y) < 0.02 }) {
                result.append(p)
            }
        }
        return result
    }

    private func ends(at p: CGPoint) -> [EndRef] {
        var refs: [EndRef] = []
        for w in drawn?.walls ?? [] {
            if hypot(w.a.x - p.x, w.a.y - p.y) < 0.02 { refs.append(EndRef(wall: w.id, isA: true)) }
            if hypot(w.b.x - p.x, w.b.y - p.y) < 0.02 { refs.append(EndRef(wall: w.id, isA: false)) }
        }
        return refs
    }

    private func setEnds(_ refs: [EndRef], to p: CGPoint) {
        guard var plan = drawn else { return }
        for ref in refs {
            guard let i = plan.walls.firstIndex(where: { $0.id == ref.wall }) else { continue }
            if ref.isA { plan.walls[i].a = p } else { plan.walls[i].b = p }
        }
        drawn = plan
    }

    private func nearestJoint(_ location: CGPoint, _ t: PlanTransform, maxDistance: CGFloat) -> CGPoint? {
        var best: (CGPoint, CGFloat)?
        for j in joints {
            let v = t.toView(j)
            let d = hypot(v.x - location.x, v.y - location.y)
            if d <= maxDistance, best == nil || d < best!.1 { best = (j, d) }
        }
        return best?.0
    }

    /// Encaixa num canto existente (ímã) ou na grade de 5 cm.
    private func snapPoint(_ p: CGPoint, excluding: [CGPoint], _ t: PlanTransform) -> CGPoint {
        let magnet = 14 / t.scale
        for j in joints where !excluding.contains(where: { hypot($0.x - j.x, $0.y - j.y) < 0.02 }) {
            if hypot(j.x - p.x, j.y - p.y) < magnet { return j }
        }
        return CGPoint(x: Self.grid(p.x), y: Self.grid(p.y))
    }

    /// Como `snapPoint`, mas também alinha com a outra ponta das paredes ligadas (ângulos retos).
    private func snapJoint(_ p: CGPoint, refs: [EndRef], _ t: PlanTransform) -> CGPoint {
        let own = refs.compactMap { ref -> CGPoint? in
            guard let w = drawn?.wall(ref.wall) else { return nil }
            return ref.isA ? w.a : w.b
        }
        var q = snapPoint(p, excluding: own, t)
        let onOtherJoint = joints.contains { j in
            hypot(j.x - q.x, j.y - q.y) < 0.001 && !own.contains { hypot($0.x - j.x, $0.y - j.y) < 0.02 }
        }
        if onOtherJoint { return q }
        for ref in refs {
            guard let w = drawn?.wall(ref.wall) else { continue }
            let other = ref.isA ? w.b : w.a
            if abs(q.x - other.x) < 0.1 { q.x = other.x }
            if abs(q.y - other.y) < 0.1 { q.y = other.y }
        }
        return q
    }

    private func moveInset(_ id: UUID, toward p: CGPoint) {
        guard var plan = drawn, let i = plan.insets.firstIndex(where: { $0.id == id }),
              let w = plan.wall(plan.insets[i].wallID), w.length > 0.01 else { return }
        let ux = (w.b.x - w.a.x) / CGFloat(w.length), uy = (w.b.y - w.a.y) / CGFloat(w.length)
        let pos = Double((p.x - w.a.x) * ux + (p.y - w.a.y) * uy)
        let half = min(plan.insets[i].width, w.length) / 2
        plan.insets[i].position = min(max((pos / 0.05).rounded() * 0.05, half), max(w.length - half, half))
        drawn = plan
    }

    private func hitWallItem(_ location: CGPoint, _ t: PlanTransform, insetsOnly: Bool = false) -> WallSelection? {
        guard let drawn else { return nil }
        for inset in drawn.insets {
            guard let c = drawn.point(of: inset) else { continue }
            let v = t.toView(c)
            let radius = max(16, CGFloat(inset.width) * t.scale / 2)
            if hypot(v.x - location.x, v.y - location.y) < radius { return .inset(inset.id) }
        }
        if insetsOnly { return nil }
        var best: (UUID, CGFloat)?
        for w in drawn.walls {
            let d = distance(location, t.toView(w.a), t.toView(w.b))
            if d < 16, best == nil || d < best!.1 { best = (w.id, d) }
        }
        if let best { return .wall(best.0) }
        return nil
    }

    private func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let l2 = (b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)
        guard l2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * (b.x - a.x) + (p.y - a.y) * (b.y - a.y)) / l2))
        return hypot(p.x - (a.x + t * (b.x - a.x)), p.y - (a.y + t * (b.y - a.y)))
    }

    private func drawWallOverlay(_ drawn: DrawnPlan, _ t: PlanTransform, in context: inout GraphicsContext) {
        let accent = Color.hsAccent
        switch wallSelection {
        case .wall(let id)?:
            if let w = drawn.wall(id) {
                var path = Path()
                path.move(to: t.toView(w.a))
                path.addLine(to: t.toView(w.b))
                context.stroke(path, with: .color(accent), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            }
        case .inset(let id)?:
            if let inset = drawn.insets.first(where: { $0.id == id }), let w = drawn.wall(inset.wallID),
               let c = drawn.point(of: inset), w.length > 0.01 {
                let ux = (w.b.x - w.a.x) / CGFloat(w.length), uy = (w.b.y - w.a.y) / CGFloat(w.length)
                let h = CGFloat(inset.width) / 2
                var path = Path()
                path.move(to: t.toView(CGPoint(x: c.x - ux * h, y: c.y - uy * h)))
                path.addLine(to: t.toView(CGPoint(x: c.x + ux * h, y: c.y + uy * h)))
                context.stroke(path, with: .color(accent), style: StrokeStyle(lineWidth: 6, lineCap: .round))
            }
        case nil:
            break
        }
        for j in joints {
            let v = t.toView(j)
            let r: CGFloat = 6
            let circle = Path(ellipseIn: CGRect(x: v.x - r, y: v.y - r, width: 2 * r, height: 2 * r))
            context.fill(circle, with: .color(.white))
            context.stroke(circle, with: .color(accent), lineWidth: 2)
        }
    }

    // MARK: - Móveis

    /// Móvel sob o dedo (ou o mais próximo, num raio de 30 cm).
    private func hitObject(_ location: CGPoint, _ t: PlanTransform) -> Int? {
        let p = t.toPlan(location)
        if let box = plan.objects.last(where: { $0.contains(p) }) { return box.id }
        let near = plan.objects.min {
            hypot($0.center.x - p.x, $0.center.y - p.y) < hypot($1.center.x - p.x, $1.center.y - p.y)
        }
        if let near, hypot(near.center.x - p.x, near.center.y - p.y) < 0.3 { return near.id }
        return nil
    }
}
