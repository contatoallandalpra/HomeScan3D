import SwiftUI

/// Planta 2D com pan/zoom. No modo de edição, arrastar um móvel move o móvel.
struct InteractivePlanView: View {
    let plan: FloorPlan
    @Binding var edits: PlanEdits
    @Binding var selected: Int?
    let editing: Bool
    let showFurniture: Bool
    let showMeasures: Bool
    /// Chamado quando um ajuste termina (para salvar).
    var onCommit: () -> Void = {}

    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1
    @State private var drag: DragMode?

    private enum DragMode {
        case pan(start: CGSize)
        case object(id: Int, start: CGPoint)
    }

    var body: some View {
        GeometryReader { geo in
            let t = PlanTransform(bounds: plan.bounds, size: geo.size, padding: 28, zoom: zoom * pinch, pan: pan)
            Canvas { context, size in
                FloorPlanRenderer(plan: plan, style: .dark, transform: t,
                                  showObjects: showFurniture, showMeasures: showMeasures, selected: selected)
                    .draw(in: &context, size: size)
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
                SpatialTapGesture().onEnded { value in
                    selected = showFurniture ? hit(value.location, t) : nil
                }
            )
        }
        .clipped()
    }

    private var magnify: some Gesture {
        MagnifyGesture()
            .updating($pinch) { value, state, _ in state = value.magnification }
            .onEnded { value in zoom = min(max(zoom * value.magnification, 0.5), 8) }
    }

    private func dragGesture(_ t: PlanTransform) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                if drag == nil {
                    if editing, showFurniture, let id = hit(value.startLocation, t) {
                        selected = id
                        drag = .object(id: id, start: edits.offsets[id] ?? .zero)
                    } else {
                        drag = .pan(start: pan)
                    }
                }
                switch drag {
                case .pan(let start):
                    pan = CGSize(width: start.width + value.translation.width,
                                 height: start.height + value.translation.height)
                case .object(let id, let start):
                    edits.offsets[id] = CGPoint(x: start.x + value.translation.width / t.scale,
                                                y: start.y + value.translation.height / t.scale)
                case nil:
                    break
                }
            }
            .onEnded { _ in
                if case .object? = drag { onCommit() }
                drag = nil
            }
    }

    /// Móvel sob o dedo (ou o mais próximo, num raio de 30 cm).
    private func hit(_ location: CGPoint, _ t: PlanTransform) -> Int? {
        let p = t.toPlan(location)
        if let box = plan.objects.last(where: { $0.contains(p) }) { return box.id }
        let near = plan.objects.min {
            hypot($0.center.x - p.x, $0.center.y - p.y) < hypot($1.center.x - p.x, $1.center.y - p.y)
        }
        if let near, hypot(near.center.x - p.x, near.center.y - p.y) < 0.3 { return near.id }
        return nil
    }
}
