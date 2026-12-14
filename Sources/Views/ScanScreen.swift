import SwiftUI
import RoomPlan

/// Tela de captura de um cômodo.
struct ScanScreen: View {
    let session: ScanSession

    @EnvironmentObject private var store: ProjectStore
    @Environment(\.dismiss) private var dismiss

    @State private var stopRequested = false
    @State private var capturedRoom: CapturedRoom?
    @State private var askName = false
    @State private var roomName = ""

    var body: some View {
        ZStack(alignment: .bottom) {
            RoomCaptureContainer(
                arSession: session.arSession,
                stopRequested: stopRequested,
                onFinished: { room in capturedRoom = room }
            )
            .ignoresSafeArea()

            controls
        }
        .alert("Nome do cômodo", isPresented: $askName) {
            TextField("Ex.: Sala, Quarto, Cozinha", text: $roomName)
            Button("Salvar") { saveRoom() }
            Button("Cancelar", role: .cancel) {}
        }
    }

    private var controls: some View {
        HStack {
            Button("Sair", role: .cancel) { dismiss() }

            Spacer()

            if capturedRoom != nil {
                Button("Salvar cômodo") { askName = true }
                    .buttonStyle(.borderedProminent)
            } else if stopRequested {
                ProgressView("Processando…")
            } else {
                Button("Concluir") { stopRequested = true }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding()
    }

    private func saveRoom() {
        guard let room = capturedRoom else { return }
        let trimmed = roomName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? "Cômodo \(store.rooms.count + 1)" : trimmed
        store.add(room, name: name, sessionID: session.id)
        dismiss()
    }
}
