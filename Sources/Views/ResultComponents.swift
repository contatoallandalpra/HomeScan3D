import SwiftUI
import UIKit

// MARK: - Estilos

extension View {
    /// Cápsula escura usada nos botões sobre o 3D/planta.
    func pillStyle(prominent: Bool = false) -> some View {
        self
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Capsule().fill(prominent ? Color.hsAccent : Color(white: 0.13).opacity(0.94)))
    }
}

struct CircleIconButton: View {
    let systemName: String
    var size: CGFloat = 44
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Circle().fill(Color(white: 0.13).opacity(0.94)))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Estatísticas

struct StatsRow: View {
    let items: [(value: Int, label: String)]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 {
                    Rectangle().fill(Color(white: 0.2)).frame(width: 1, height: 30)
                }
                VStack(spacing: 2) {
                    Text("\(item.value)")
                        .font(.title3.weight(.bold).monospacedDigit())
                        .contentTransition(.numericText())
                    Text(item.label)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

/// Linha clicável estilo cartão ("Objetos detectados  Cama, Sofá +3  >").
struct DisclosureCard: View {
    let title: String
    let detail: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(title).foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(detail)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 15)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(white: 0.11)))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Objetos detectados

struct DetectedObjectsSheet: View {
    let counts: [(category: String, count: Int)]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                if counts.isEmpty {
                    ContentUnavailableView("Nenhum objeto", systemImage: "sofa",
                                           description: Text("O scan não encontrou móveis."))
                        .padding(.top, 40)
                } else {
                    FlowLayout(spacing: 10) {
                        ForEach(Array(counts.enumerated()), id: \.offset) { _, item in
                            HStack(spacing: 8) {
                                Image(systemName: PlanCatalog.icon(item.category))
                                    .foregroundStyle(Color.hsAccent)
                                Text("\(item.count) \(PlanCatalog.name(item.category, count: item.count))")
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(Color(white: 0.17)))
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("Objetos detectados")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } }
            }
        }
    }
}

// MARK: - Medidas

struct MeasurementsSheet: View {
    let measurements: PlanMeasurements
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(PlanFormat.lines(measurements).enumerated()), id: \.offset) { _, row in
                        LabeledContent(row.0) { Text(row.1).monospacedDigit() }
                    }
                } footer: {
                    Text("Medidas aproximadas do LiDAR (margem de alguns centímetros).")
                }
                if !measurements.wallLengths.isEmpty {
                    Section("Comprimento de cada parede") {
                        ForEach(Array(measurements.wallLengths.enumerated()), id: \.offset) { index, length in
                            LabeledContent("Parede \(index + 1)") { Text(PlanFormat.meters(length)).monospacedDigit() }
                        }
                    }
                }
            }
            .navigationTitle("Medidas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } }
            }
        }
    }
}

// MARK: - Layout em fluxo (chips)

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(maxWidth: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(maxWidth: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let extra = rows[rows.count - 1].indices.isEmpty ? size.width : size.width + spacing
            if rows[rows.count - 1].width + extra > maxWidth, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width += row.indices.isEmpty ? size.width : size.width + spacing
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows.filter { !$0.indices.isEmpty }
    }
}

// MARK: - Compartilhar

struct SharedFile: Identifiable {
    let id = UUID()
    let url: URL
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
