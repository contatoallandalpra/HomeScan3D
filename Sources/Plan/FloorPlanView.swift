import SwiftUI

/// Desenha a planta baixa com as medidas de cada parede e a área do piso.
/// Sempre em fundo branco (como papel), inclusive no modo escuro.
struct FloorPlanView: View {
    let plan: FloorPlan
    var showObjects = true

    var body: some View {
        Canvas { context, size in
            FloorPlanRenderer(plan: plan, showObjects: showObjects).draw(in: &context, size: size)
        }
        .background(Color.white)
    }
}

private struct FloorPlanRenderer {
    let plan: FloorPlan
    let showObjects: Bool

    func draw(in context: inout GraphicsContext, size: CGSize) {
        let bounds = plan.bounds
        guard !bounds.isNull, size.width > 100, size.height > 100 else { return }

        let pad: CGFloat = 48
        let w = max(bounds.width, 0.5)
        let h = max(bounds.height, 0.5)
        let scale = min((size.width - 2 * pad) / w, (size.height - 2 * pad) / h)
        let ox = (size.width - bounds.width * scale) / 2 - bounds.minX * scale
        let oy = (size.height - bounds.height * scale) / 2 - bounds.minY * scale
        let center = CGPoint(x: size.width / 2, y: size.height / 2)

        func p(_ q: CGPoint) -> CGPoint { CGPoint(x: q.x * scale + ox, y: q.y * scale + oy) }

        func polygon(_ points: [CGPoint]) -> Path {
            var path = Path()
            guard let first = points.first else { return path }
            path.move(to: p(first))
            for q in points.dropFirst() { path.addLine(to: p(q)) }
            path.closeSubpath()
            return path
        }

        func line(_ s: PlanSegment) -> Path {
            var path = Path()
            path.move(to: p(s.a))
            path.addLine(to: p(s.b))
            return path
        }

        // Piso
        for area in plan.areas {
            context.fill(polygon(area.polygon), with: .color(Color(white: 0.93)))
        }

        // Móveis
        if showObjects {
            for object in plan.objects {
                let path = polygon(object.corners)
                context.fill(path, with: .color(Color.blue.opacity(0.10)))
                context.stroke(path, with: .color(Color.blue.opacity(0.45)), lineWidth: 1)
                let c = centroid(object.corners.map(p))
                let rect = path.boundingRect
                if min(rect.width, rect.height) > 26 {
                    let text = context.resolve(Text(object.name).font(.system(size: 9)).foregroundColor(.blue))
                    context.draw(text, at: c, anchor: .center)
                }
            }
        }

        // Paredes
        var walls = Path()
        for s in plan.walls { walls.addPath(line(s)) }
        context.stroke(walls, with: .color(.black), style: StrokeStyle(lineWidth: 5, lineCap: .square))

        // Aberturas, portas e janelas (abrem um vão na parede)
        for s in plan.openings {
            context.stroke(line(s), with: .color(.white), lineWidth: 7)
            context.stroke(line(s), with: .color(.gray), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
        for s in plan.doors {
            context.stroke(line(s), with: .color(.white), lineWidth: 7)
            context.stroke(line(s), with: .color(Color.brown), lineWidth: 2.5)
        }
        for s in plan.windows {
            context.stroke(line(s), with: .color(.white), lineWidth: 7)
            context.stroke(line(s), with: .color(Color.cyan), lineWidth: 3)
        }

        // Medida de cada parede, do lado de fora
        for s in plan.walls {
            let a = p(s.a), b = p(s.b)
            let len = hypot(b.x - a.x, b.y - a.y)
            guard len > 28 else { continue }
            let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            var n = CGPoint(x: -(b.y - a.y) / len, y: (b.x - a.x) / len)
            if (mid.x - center.x) * n.x + (mid.y - center.y) * n.y < 0 { n = CGPoint(x: -n.x, y: -n.y) }
            let at = CGPoint(x: mid.x + n.x * 14, y: mid.y + n.y * 14)
            label(PlanFormat.meters(s.length), at: at, font: .system(size: 11, weight: .medium), in: &context)
        }

        // Área de cada piso
        for area in plan.areas {
            label(PlanFormat.squareMeters(area.area), at: p(area.centroid),
                  font: .system(size: 15, weight: .bold), in: &context)
        }

        // Escala de 1 m
        let bar = CGRect(x: 16, y: size.height - 22, width: scale, height: 4)
        if bar.width > 10, bar.width < size.width - 40 {
            context.fill(Path(bar), with: .color(.black))
            let text = context.resolve(Text("1 m").font(.system(size: 10)).foregroundColor(.black))
            context.draw(text, at: CGPoint(x: bar.maxX + 6, y: bar.midY), anchor: .leading)
        }
    }

    private func label(_ string: String, at point: CGPoint, font: Font, in context: inout GraphicsContext) {
        let text = context.resolve(Text(string).font(font).foregroundColor(.black))
        let size = text.measure(in: CGSize(width: 300, height: 60))
        let rect = CGRect(x: point.x - size.width / 2 - 3, y: point.y - size.height / 2 - 1,
                          width: size.width + 6, height: size.height + 2)
        context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(.white.opacity(0.85)))
        context.draw(text, at: point, anchor: .center)
    }

    private func centroid(_ points: [CGPoint]) -> CGPoint {
        guard !points.isEmpty else { return .zero }
        let n = CGFloat(points.count)
        return CGPoint(x: points.reduce(CGFloat(0)) { $0 + $1.x } / n, y: points.reduce(CGFloat(0)) { $0 + $1.y } / n)
    }
}
