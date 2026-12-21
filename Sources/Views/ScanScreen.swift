import SwiftUI
import RoomPlan

/// Tela de captura. Escaneia um cômodo atrás do outro na mesma sessão AR,
/// sem sair da tela, para que os cômodos possam ser juntados numa casa.
struct ScanScreen: View {
    let session: ScanSession

    @EnvironmentObject private var store: ProjectStore
    @Environment(\.dismiss) private var dismiss

    @State private var scanIndex = 0
    @State private var stopRequested = false
    @State private var capturedRoom: CapturedRoom?
    @State private var capturedSummary = ""
    @State private var askName = false
    @State private var roomName = ""
    @State private var savedNames: [String] = []
    @State private var justSaved = false

    var body: some View {
        ZStack(alignment: .bottom) {
            RoomCaptureContainer(
                arSession: session.arSession,
                scanIndex: scanIndex,
                stopRequested: stopRequested,
                onFinished: { room in
                    capturedRoom = room
                    capturedSummary = PlanFormat.summary(FloorPlan(room: room).measurements)
                }
            )
            .ignoresSafeArea()

            // Malha do LiDAR ao vivo + véu azul no que falta escanear.
            LiveMeshOverlay(
                arSession: session.arSession,
                active: capturedRoom == nil && !stopRequested && !justSaved
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            controls
        }
        .alert("Nome do cômodo", isPresented: $askName) {
            TextField("Ex.: Sala, Quarto, Cozinha", text: $roomName)
            Button("Salvar") { saveRoom() }
            Button("Cancelar", role: .cancel) {}
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if capturedRoom != nil {
                Text(capturedSummary)
                    .font(.subheadline.monospacedDigit())
            } else if justSaved {
                Text("\(savedNames.last ?? "Cômodo") salvo. Passe pela porta até o próximo cômodo e toque em Próximo cômodo, ou em Terminar.")
                    .font(.subheadline)
            }

            HStack {
                if justSaved {
                    Button("Terminar") { dismiss() }
                    Spacer()
                    Button("Próximo cômodo") { nextRoom() }
                        .buttonStyle(.borderedProminent)
                } else if capturedRoom != nil {
                    Button("Refazer") { nextRoom() }
                    Spacer()
                    Button("Salvar cômodo") { askName = true }
                        .buttonStyle(.borderedProminent)
                } else if stopRequested {
                    Button("Sair", role: .cancel) { dismiss() }
                    Spacer()
                    ProgressView("Processando…")
                } else {
                    Button("Sair", role: .cancel) { dismiss() }
                    Spacer()
                    Button("Concluir") { stopRequested = true }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding()
    }

    private func nextRoom() {
        capturedRoom = nil
        capturedSummary = ""
        justSaved = false
        stopRequested = false
        scanIndex += 1
    }

    private func saveRoom() {
        guard let room = capturedRoom else { return }
        let trimmed = roomName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? "Cômodo \(store.rooms.count + 1)" : trimmed
        store.add(room, name: name, sessionID: session.id)
        savedNames.append(name)
        roomName = ""
        capturedRoom = nil
        justSaved = true
    }
}
