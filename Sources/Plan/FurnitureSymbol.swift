import SwiftUI

/// Símbolos de móveis em planta baixa (cama com travesseiros, sofá com braços, vaso, pia…),
/// desenhados no sistema local de cada móvel para acompanhar a rotação.
enum FurnitureSymbol {
    static func draw(_ box: PlanBox, transform t: PlanTransform, style: PlanStyle,
                     highlighted: Bool, in context: inout GraphicsContext) {
        func m(_ s: CGFloat, _ u: CGFloat) -> CGPoint { t.toView(box.local(s, u)) }

        func quad(_ s0: CGFloat, _ t0: CGFloat, _ s1: CGFloat, _ t1: CGFloat) -> Path {
            var p = Path()
            p.move(to: m(s0, t0)); p.addLine(to: m(s1, t0))
            p.addLine(to: m(s1, t1)); p.addLine(to: m(s0, t1))
            p.closeSubpath()
            return p
        }

        /// Superelipse: expoente 1 = elipse, perto de 0 = retângulo arredondado.
        func oval(_ cs: CGFloat, _ ct: CGFloat, _ rs: CGFloat, _ rt: CGFloat, _ e: CGFloat = 1) -> Path {
            var p = Path()
            for k in 0..<36 {
                let a = CGFloat(k) / 36 * 2 * .pi
                let c = cos(a), s = sin(a)
                let x = cs + rs * (c < 0 ? -1 : 1) * pow(abs(c), e)
                let y = ct + rt * (s < 0 ? -1 : 1) * pow(abs(s), e)
                if k == 0 { p.move(to: m(x, y)) } else { p.addLine(to: m(x, y)) }
            }
            p.closeSubpath()
            return p
        }

        func segment(_ s0: CGFloat, _ t0: CGFloat, _ s1: CGFloat, _ t1: CGFloat) -> Path {
            var p = Path()
            p.move(to: m(s0, t0)); p.addLine(to: m(s1, t1))
            return p
        }

        func circle(_ s: CGFloat, _ u: CGFloat, radius: CGFloat) -> Path {
            let c = m(s, u)
            return Path(ellipseIn: CGRect(x: c.x - radius, y: c.y - radius, width: 2 * radius, height: 2 * radius))
        }

        let minSide = min(box.width, box.depth) * t.scale
        let outline = quad(0, 0, 1, 1)
        context.fill(outline, with: .color(style.symbolFill))

        var detail = Path()
        switch box.category {
        case "bed":
            if box.width > 1.2 {
                detail.addPath(oval(0.27, 0.12, 0.19, 0.07, 0.3))
                detail.addPath(oval(0.73, 0.12, 0.19, 0.07, 0.3))
            } else {
                detail.addPath(oval(0.5, 0.12, 0.35, 0.07, 0.3))
            }
            detail.addPath(segment(0, 0.27, 1, 0.27))
            detail.addPath(segment(0, 0.82, 1, 0.82))
        case "sofa":
            detail.addPath(quad(0, 0, 1, 0.26))
            detail.addPath(quad(0, 0.26, 0.12, 1))
            detail.addPath(quad(0.88, 0.26, 1, 1))
            let seats = max(1, min(4, Int((box.width / 0.75).rounded())))
            if seats > 1 {
                for i in 1..<seats {
                    let s = 0.12 + 0.76 * CGFloat(i) / CGFloat(seats)
                    detail.addPath(segment(s, 0.26, s, 1))
                }
            }
        case "chair":
            detail.addPath(quad(0.05, 0, 0.95, 0.2))
            detail.addPath(oval(0.5, 0.6, 0.38, 0.32, 0.35))
        case "table":
            detail.addPath(quad(0.06, 0.08, 0.94, 0.92))
        case "toilet":
            detail.addPath(oval(0.5, 0.14, 0.42, 0.12, 0.35))
            detail.addPath(oval(0.5, 0.62, 0.34, 0.33))
            detail.addPath(oval(0.5, 0.64, 0.22, 0.22))
        case "sink":
            detail.addPath(oval(0.5, 0.58, 0.36, 0.3, 0.45))
            detail.addPath(circle(0.5, 0.6, radius: max(1.5, minSide * 0.05)))
            detail.addPath(segment(0.5, 0.06, 0.5, 0.24))
        case "bathtub":
            detail.addPath(oval(0.5, 0.5, 0.44, 0.38, 0.3))
            detail.addPath(circle(0.84, 0.5, radius: max(1.5, minSide * 0.04)))
        case "storage":
            detail.addPath(segment(0.5, 0, 0.5, 1))
            detail.addPath(segment(0, 0.86, 1, 0.86))
        case "refrigerator":
            detail.addPath(segment(0, 0.82, 1, 0.82))
            detail.addPath(segment(0.12, 0.9, 0.3, 0.9))
        case "stove":
            let r = max(2, minSide * 0.14)
            for (s, u) in [(0.28, 0.3), (0.72, 0.3), (0.28, 0.7), (0.72, 0.7)] as [(CGFloat, CGFloat)] {
                detail.addPath(circle(s, u, radius: r))
            }
        case "oven":
            detail.addPath(quad(0.1, 0.15, 0.9, 0.85))
        case "dishwasher":
            detail.addPath(quad(0.1, 0.1, 0.9, 0.9))
            detail.addPath(segment(0.1, 0.25, 0.9, 0.25))
        case "washerDryer":
            detail.addPath(circle(0.5, 0.55, radius: max(2, minSide * 0.32)))
        case "television":
            detail.addPath(segment(0.04, 0.5, 0.96, 0.5))
        case "fireplace":
            detail.addPath(quad(0.18, 0, 0.82, 0.6))
        case "stairs":
            let steps = max(3, Int(box.depth / 0.28))
            for i in 1..<steps {
                let u = CGFloat(i) / CGFloat(steps)
                detail.addPath(segment(0, u, 1, u))
            }
            detail.addPath(segment(0.5, 0.92, 0.5, 0.08))
        default:
            detail.addPath(segment(0, 0, 1, 1))
            detail.addPath(segment(1, 0, 0, 1))
        }

        let color = highlighted ? style.accent : style.symbol
        context.stroke(detail, with: .color(color), lineWidth: 0.9)
        context.stroke(outline, with: .color(color), lineWidth: highlighted ? 2 : 1.2)
    }
}
