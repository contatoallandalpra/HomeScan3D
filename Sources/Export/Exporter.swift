import Foundation
import ModelIO
import RoomPlan

enum ExportError: LocalizedError {
    case objNotSupported

    var errorDescription: String? {
        switch self {
        case .objNotSupported: return "Este aparelho não consegue exportar OBJ."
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

    /// Converte um USDZ já exportado para OBJ via ModelIO.
    static func obj(from usdzURL: URL) throws -> URL {
        guard MDLAsset.canExportFileExtension("obj") else { throw ExportError.objNotSupported }
        let asset = MDLAsset(url: usdzURL)
        let url = usdzURL.deletingPathExtension().appendingPathExtension("obj")
        try? FileManager.default.removeItem(at: url)
        try asset.export(to: url)
        return url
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
