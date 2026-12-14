import Foundation
import ModelIO
import RoomPlan
import SceneKit
import SwiftUI
import UIKit

enum ExportError: LocalizedError {
    case objNotSupported
    case renderFailed
    case unavailable

    var errorDescription: String? {
        switch self {
        case .objNotSupported: return "Este aparelho não consegue exportar OBJ."
        case .renderFailed: return "Não foi possível gerar o arquivo."
        case .unavailable: return "O modelo ainda não está pronto."
        }
    }
}

/// Exporta para Documents/Exports (visível no app Arquivos).
enum Exporter {
    static func usdz(room: CapturedRoom, name: String) throws -> URL {
        let url = try fileURL(name, ext: "usdz")
        try room.export(to: url)
        return url
    }

    static func usdz(structure: CapturedStructure, name: String) throws -> URL {
        let url = try fileURL(name, ext: "usdz")
        try structure.export(to: url)
        return url
    }

    /// USDZ a partir da cena 3D do app (usado no apartamento de exemplo).
    static func usdz(scene: SCNScene, name: String) throws -> URL {
        let url = try fileURL(name, ext: "usdz")
        guard scene.write(to: url, options: nil, delegate: nil, progressHandler: nil) else {
            throw ExportError.renderFailed
        }
        return url
    }

    /// USDZ para visualizar no Quick Look, guardado em cache pelo id do cômodo.
    /// Só é gerado na primeira vez; depois abre na hora.
    static func previewUSDZ(room: CapturedRoom, id: UUID) throws -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let folder = caches.appendingPathComponent("Previews", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(id.uuidString).appendingPathExtension("usdz")
        if !FileManager.default.fileExists(atPath: url.path) {
            try room.export(to: url)
        }
        return url
    }

    /// Converte um USDZ já exportado para OBJ via ModelIO.
    static func obj(from usdzURL: URL) throws -> URL {
        guard MDLAsset.canExportFileExtension("obj") else { throw ExportError.objNotSupported }
        let asset = MDLAsset(url: usdzURL)
        let url = usdzURL.deletingPathExtension().appendingPathExtension("obj")
        try? FileManager.default.removeItem(at: url)
        try asset.export(to: url)
        return url
    }

    /// Salva a planta com as medidas em PDF e PNG.
    @MainActor
    static func floorPlan(_ plan: FloorPlan, title: String, name: String) throws -> (pdf: URL, png: URL?) {
        let page = PlanSheet(plan: plan, title: title)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: page)

        let pdfURL = try fileURL(name + " - planta", ext: "pdf")
        var rendered = false
        renderer.render { size, draw in
            var box = CGRect(origin: .zero, size: size)
            guard let ctx = CGContext(pdfURL as CFURL, mediaBox: &box, nil) else { return }
            ctx.beginPDFPage(nil)
            draw(ctx)
            ctx.endPDFPage()
            ctx.closePDF()
            rendered = true
        }
        guard rendered else { throw ExportError.renderFailed }

        renderer.scale = 2
        var pngURL: URL?
        if let png = renderer.uiImage?.pngData() {
            let url = try fileURL(name + " - planta", ext: "png")
            try png.write(to: url, options: .atomic)
            pngURL = url
        }
        return (pdfURL, pngURL)
    }

    private static func fileURL(_ name: String, ext: String) throws -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = docs.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let safe = name
            .components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>"))
            .joined(separator: "-")
        let url = folder.appendingPathComponent(safe).appendingPathExtension(ext)
        try? FileManager.default.removeItem(at: url)
        return url
    }
}

/// Folha da planta usada no PDF/PNG: título, desenho e tabela de medidas.
private struct PlanSheet: View {
    let plan: FloorPlan
    let title: String

    var body: some View {
        let m = plan.measurements
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.title.bold())
            FloorPlanView(plan: plan)
                .frame(width: 760, height: 760)
                .border(Color.gray.opacity(0.4))
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(PlanFormat.lines(m).enumerated()), id: \.offset) { _, row in
                    HStack {
                        Text(row.0).foregroundColor(.gray)
                        Spacer()
                        Text(row.1)
                    }
                }
                if !m.wallLengths.isEmpty {
                    Text("Paredes: " + m.wallLengths.map(PlanFormat.meters).joined(separator: ", "))
                        .font(.caption)
                        .foregroundColor(.gray)
                        .padding(.top, 4)
                }
            }
            .font(.body)
            Text("Gerado pelo HomeScan3D · medidas aproximadas do LiDAR")
                .font(.caption2)
                .foregroundColor(.gray)
        }
        .foregroundColor(.black)
        .padding(32)
        .frame(width: 824)
        .background(Color.white)
    }
}
