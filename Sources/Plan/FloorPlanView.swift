import SwiftUI

/// Cores da planta: tema escuro (tela) e papel (PDF/PNG).
struct PlanStyle {
    var background: Color
    var grid: Color?
    var floor: Color
    var wall: Color
    var symbol: Color
    var symbolFill: Color
    var text: Color
    var labelBackground: Color
    var accent: Color

    static let dark = PlanStyle(
        background: .hsCanvas,
        grid: Color.white.opacity(0.033),
        floor: .hsSurface,
        wall: Color(white: 0.92),
        symbol: Color(white: 0.62),
        symbolFill: Color(white: 0.17),
        text: Color(white: 0.92),
        labelBackground: Color.black.opacity(0.55),
        accent: .hsAccent
    )

    static let paper = PlanStyle(
        background: .white,
        grid: nil,
        floor: Color(white: 0.95),
        wall: .black,
        symbol: Color(white: 0.35),
        symbolFill: .white,
        text: .black,
        labelBackground: Color.white.opacity(0.85),
        accent: .blue
    )
}

/// Converte metros da planta em pontos da tela, com zoom e deslocamento.
struct PlanTransform {
    let scale: CGFloat
    let ox: CGFloat
    let oy: CGFloat

    init(bounds: CGRect, size: CGSize, padding: CGFloat, zoom: CGFloat = 1, pan: CGSize = .zero) {
        let b = bounds.isNull ? CGRect(x: 0, y: 0, width: 1, height: 1) : bounds
        let w = max(b.width, 0.5), h = max(b.height, 0.5)
        let availW = max(size.width - 2 * padding, 10)
        let availH = max(size.height - 2 * padding, 10)
        let s0 = min(availW / w, availH / h)
        let ox0 = (size.width - b.width * s0) / 2 - b.minX * s0
        let oy0 = (size.height - b.height * s0) / 2 - b.minY * s0
        let cx = size.width / 2, cy = size.height / 2
        scale = s0 * zoom
        ox = cx + zoom * (ox0 - cx) + pan.width
        oy = cy + zoom * (oy0 - cy) + pan.height
    }

    func toView(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * scale + ox, y: p.y * scale + oy) }
    func toPlan(_ v: CGPoint) -> CGPoint { CGPoint(x: (v.x - ox) / scale, y: (v.y - oy) / scale) }
}

/// Planta estática (usada no PDF/PNG).
struct FloorPlanView: View {
    let plan: FloorPlan
    var style: PlanStyle = .paper
    var showObjects = true
    var showMeasures = true

    var body: some View {
        Canvas { context, size in
            let t = PlanTransform(bounds: plan.bounds, size: size, padding: 48)
            FloorPlanRenderer(plan: plan, style: style, transform: t,
                              showObjects: showObjects, showMeasures: showMeasures)
                .draw(in: &context, size: size)
        }
    }
}

/// Desenha a planta com símbolos de arquitetura: paredes, portas com arco de abertura,
/// janelas, móveis e, opcionalmente, as cotas.
struct FloorPlanRenderer {
    let plan: FloorPlan
    let style: PlanStyle
    let transform: PlanTransform
    var showObjects = true
    var showMeasures = true
    var selected: Int?

    func draw(in context: inout GraphicsContext, size: CGSize) {
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(style.background))
        let t = transform
        if let grid = style.grid { drawGrid(grid, size: size, in: &context) }

        let bounds = plan.bounds
        guard !bounds.isNull else { return }
        let wallWidth = max(3, min(12, 0.12 * t.scale))
        let planCenter = t.toView(CGPoint(x: bounds.midX, y: bounds.midY))

        func polygon(_ points: [CGPoint]) -> Path {
            var path = Path()
            guard let first = points.first else { return path }
            path.move(to: t.toView(first))
            for q in points.dropFirst() { path.addLine(to: t.toView(q)) }
            path.closeSubpath()
            return path
        }

        func line(_ s: PlanSegment) -> Path {
            var path = Path()
            path.move(to: t.toView(s.a))
            path.addLine(to: t.toView(s.b))
            return path
        }

        // Piso
        for area in plan.areas {
            context.fill(polygon(area.polygon), with: .color(style.floor))
        }

        // Móveis
        if showObjects {
            for object in plan.objects {
                FurnitureSymbol.draw(object, transform: t, style: style,
                                     highlighted: object.id == selected, in: &context)
            }
        }

        // Paredes
        var walls = Path()
        for s in plan.walls { walls.addPath(line(s)) }
        context.stroke(walls, with: .color(style.wall), style: StrokeStyle(lineWidth: wallWidth, lineCap: .square))

        // Nichos: recuo aberto atrás da parede (o preenchimento apaga o trecho da parede)
        for niche in plan.niches {
            let shape = polygon(niche.corners)
            context.fill(shape, with: .color(style.floor))
            var sides = Path()
            let c = niche.corners.map(t.toView)
            sides.move(to: c[0]); sides.addLine(to: c[3]); sides.addLine(to: c[2]); sides.addLine(to: c[1])
            context.stroke(sides, with: .color(style.wall), lineWidth: 1.4)
        }

        // Vigas: projeção tracejada no chão
        for beam in plan.beams {
            context.stroke(polygon(beam.corners), with: .color(style.symbol),
                           style: StrokeStyle(lineWidth: 1.2, dash: [7, 4]))
        }

        // Vão na parede
        func gap(_ s: PlanSegment) {
            context.stroke(line(s), with: .color(style.background),
                           style: StrokeStyle(lineWidth: wallWidth + 2, lineCap: .butt))
        }

        // Aberturas sem porta
        for s in plan.openings {
            gap(s)
            context.stroke(line(s), with: .color(style.symbol), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }

        // Portas: folha + arco tracejado, abrindo para dentro do cômodo
        for s in plan.doors {
            gap(s)
            let a = t.toView(s.a), b = t.toView(s.b)
            let len = hypot(b.x - a.x, b.y - a.y)
            guard len > 4 else { continue }
            let u = CGPoint(x: (b.x - a.x) / len, y: (b.y - a.y) / len)
            var n = CGPoint(x: -u.y, y: u.x)
            let inside = interiorPoint(near: s.mid).map(t.toView) ?? planCenter
            let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            if (inside.x - mid.x) * n.x + (inside.y - mid.y) * n.y < 0 { n = CGPoint(x: -n.x, y: -n.y) }

            var leaf = Path()
            leaf.move(to: a)
            leaf.addLine(to: CGPoint(x: a.x + n.x * len, y: a.y + n.y * len))
            context.stroke(leaf, with: .color(style.wall), lineWidth: 1.6)

            let a0 = atan2(n.y, n.x)
            var delta = atan2(u.y, u.x) - a0
            while delta > .pi { delta -= 2 * .pi }
            while delta < -.pi { delta += 2 * .pi }
            var arc = Path()
            for k in 0...20 {
                let ang = a0 + delta * CGFloat(k) / 20
                let q = CGPoint(x: a.x + cos(ang) * len, y: a.y + sin(ang) * len)
                if k == 0 { arc.move(to: q) } else { arc.addLine(to: q) }
            }
            context.stroke(arc, with: .color(style.symbol), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }

        // Janelas: duas linhas finas e uma central
        for s in plan.windows {
            gap(s)
            let a = t.toView(s.a), b = t.toView(s.b)
            let len = hypot(b.x - a.x, b.y - a.y)
            guard len > 2 else { continue }
            let h = wallWidth / 2
            let n = CGPoint(x: -(b.y - a.y) / len * h, y: (b.x - a.x) / len * h)
            var path = Path()
            for k: CGFloat in [-1, 0, 1] {
                path.move(to: CGPoint(x: a.x + n.x * k, y: a.y + n.y * k))
                path.addLine(to: CGPoint(x: b.x + n.x * k, y: b.y + n.y * k))
            }
            for p in [a, b] {
                path.move(to: CGPoint(x: p.x - n.x, y: p.y - n.y))
                path.addLine(to: CGPoint(x: p.x + n.x, y: p.y + n.y))
            }
            context.stroke(path, with: .color(style.wall), lineWidth: 1.2)
        }

        if showMeasures {
            // Medida de cada parede, do lado de fora
            for s in plan.walls {
                let a = t.toView(s.a), b = t.toView(s.b)
                let len = hypot(b.x - a.x, b.y - a.y)
                guard len > 40 else { continue }
                let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                var n = CGPoint(x: -(b.y - a.y) / len, y: (b.x - a.x) / len)
                if (mid.x - planCenter.x) * n.x + (mid.y - planCenter.y) * n.y < 0 { n = CGPoint(x: -n.x, y: -n.y) }
                let off = wallWidth / 2 + 11
                label(PlanFormat.meters(s.length), at: CGPoint(x: mid.x + n.x * off, y: mid.y + n.y * off),
                      font: .system(size: 10, weight: .medium), in: &context)
            }
            // Área de cada piso
            for area in plan.areas {
                label(PlanFormat.squareMeters(area.area), at: t.toView(area.centroid),
                      font: .system(size: 13, weight: .bold), in: &context)
            }
        }

        // Nome do móvel selecionado
        if let selected, let box = plan.objects.first(where: { $0.id == selected }) {
            let c = t.toView(box.center)
            let text = context.resolve(Text(box.name).font(.system(size: 12, weight: .semibold)).foregroundColor(.white))
            let sz = text.measure(in: CGSize(width: 300, height: 40))
            let rect = CGRect(x: c.x - sz.width / 2 - 8, y: c.y - sz.height / 2 - 4, width: sz.width + 16, height: sz.height + 8)
            context.fill(Path(roundedRect: rect, cornerRadius: rect.height / 2), with: .color(style.accent))
            context.draw(text, at: c, anchor: .center)
        }

        // Escala de 1 m
        let bar = CGRect(x: 16, y: size.height - 22, width: t.scale, height: 3)
        if bar.width > 10, bar.width < size.width / 2 {
            context.fill(Path(bar), with: .color(style.text.opacity(0.8)))
            let text = context.resolve(Text("1 m").font(.system(size: 10)).foregroundColor(style.text))
            context.draw(text, at: CGPoint(x: bar.maxX + 6, y: bar.midY), anchor: .leading)
        }
    }

    /// Centro do piso mais próximo, para saber para que lado a porta abre.
    private func interiorPoint(near p: CGPoint) -> CGPoint? {
        plan.areas.min { hypot($0.centroid.x - p.x, $0.centroid.y - p.y) < hypot($1.centroid.x - p.x, $1.centroid.y - p.y) }?.centroid
    }

    private func drawGrid(_ color: Color, size: CGSize, in context: inout GraphicsContext) {
        let t = transform
        var step: CGFloat = 0.5
        while step * t.scale < 14 { step *= 2 }
        let p0 = t.toPlan(.zero), p1 = t.toPlan(CGPoint(x: size.width, y: size.height))
        var path = Path()
        var x = (p0.x / step).rounded(.down) * step
        while x <= p1.x {
            let vx = t.toView(CGPoint(x: x, y: 0)).x
            path.move(to: CGPoint(x: vx, y: 0)); path.addLine(to: CGPoint(x: vx, y: size.height))
            x += step
        }
        var y = (p0.y / step).rounded(.down) * step
        while y <= p1.y {
            let vy = t.toView(CGPoint(x: 0, y: y)).y
            path.move(to: CGPoint(x: 0, y: vy)); path.addLine(to: CGPoint(x: size.width, y: vy))
            y += step
        }
        context.stroke(path, with: .color(color), lineWidth: 0.6)
    }

    private func label(_ string: String, at point: CGPoint, font: Font, in context: inout GraphicsContext) {
        let text = context.resolve(Text(string).font(font).foregroundColor(style.text))
        let size = text.measure(in: CGSize(width: 300, height: 60))
        let rect = CGRect(x: point.x - size.width / 2 - 4, y: point.y - size.height / 2 - 1,
                          width: size.width + 8, height: size.height + 2)
        context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(style.labelBackground))
        context.draw(text, at: point, anchor: .center)
    }
}

extension Color {
    /// Azul de destaque do app.
    static let hsAccent = Color(red: 0.40, green: 0.70, blue: 1.00)
    static let hsAction = Color(red: 0.10, green: 0.35, blue: 0.83)
    static let hsCanvas = Color(red: 0.045, green: 0.06, blue: 0.09)
    static let hsSurface = Color(red: 0.095, green: 0.12, blue: 0.17)
}
