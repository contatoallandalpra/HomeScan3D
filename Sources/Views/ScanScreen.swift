import SwiftUI
import AVFoundation
import RoomPlan

struct ScanScreen: View {
    let session: ScanSession

    @EnvironmentObject private var store: ProjectStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    private enum Phase {
        case scanning, processing, review, saved, failed
    }

    @State private var phase: Phase = .scanning
    @State private var permission = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var scanIndex = 0
    @State private var capturedRoom: CapturedRoom?
    @State private var plan: FloorPlan?
    @State private var hint: String?
    @State private var meshWarning: String?
    @State private var coaching = true
    @State private var failure = ""
    @State private var askName = false
    @State private var confirmExit = false
    @State private var roomName = ""
    @State private var savedName = ""
    @State private var previewPlan = false

    var body: some View {
        ZStack {
            Color.hsCanvas.ignoresSafeArea()
            if permission == .authorized {
                RoomCaptureContainer(
                    arSession: session.arSession,
                    scanIndex: scanIndex,
                    stopRequested: phase != .scanning,
                    onHint: { if hint != $0 { hint = $0 } },
                    onMeshWarning: { meshWarning = $0 },
                    onReady: { withAnimation { coaching = false } },
                    onFinished: receive
                )
                .ignoresSafeArea()
                .allowsHitTesting(false)
                if phase == .review, let capturedRoom, let plan {
                    review(room: capturedRoom, plan: plan)
                } else {
                    if phase == .scanning && coaching {
                        ScanCoachingView().transition(.opacity)
                    }
                    VStack(spacing: 0) {
                        Spacer()
                        switch phase {
                        case .scanning: captureControls
                        case .processing:
                            HStack(spacing: 16) {
                                ProgressView("Montando o cômodo…").tint(.white)
                                Button("Sair") { confirmExit = true }
                            }
                            .padding(20).background(.black.opacity(0.8), in: Capsule())
                        case .failed: errorPanel
                        case .saved: nextPanel
                        case .review: EmptyView()
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 14)
                }
            } else if permission == .notDetermined {
                ProgressView("Preparando a câmera…")
            } else {
                ContentUnavailableView {
                    Label("Sem acesso à câmera", systemImage: "camera")
                } description: {
                    Text("Permita o uso da câmera nos Ajustes para escanear com o LiDAR.")
                } actions: {
                    Button("Voltar") { dismiss() }
                    if permission == .denied {
                        Button("Abrir Ajustes") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }.buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .task {
            if permission == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .video)
                permission = AVCaptureDevice.authorizationStatus(for: .video)
            }
        }
        .onChange(of: scenePhase) { _, state in
            if state == .active { permission = AVCaptureDevice.authorizationStatus(for: .video) }
        }
        .alert("Nome do cômodo", isPresented: $askName) {
            TextField("Ex.: Sala de estar", text: $roomName)
            Button("Salvar") { saveRoom() }
            Button("Cancelar", role: .cancel) {}
        }
        .confirmationDialog("Descartar a captura atual?", isPresented: $confirmExit, titleVisibility: .visible) {
            Button("Descartar e sair", role: .destructive) { dismiss() }
            Button("Continuar", role: .cancel) {}
        } message: {
            Text("Os cômodos já salvos serão mantidos. Esta sessão de captura será encerrada.")
        }
        .sensoryFeedback(.success, trigger: phase == .saved) { _, saved in saved }
    }

    private var captureControls: some View {
        VStack(spacing: 12) {
            if let meshWarning {
                Label(meshWarning, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 16))
                    .allowsHitTesting(false)
            }
            if let hint, !coaching {
                Text(hint).font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.black.opacity(0.72), in: Capsule())
                    .allowsHitTesting(false)
            }
            HStack {
                Button { confirmExit = true } label: {
                    Image(systemName: "xmark")
                        .font(.headline).frame(width: 50, height: 50)
                        .background(.black.opacity(0.72), in: Circle())
                }
                .accessibilityLabel("Sair do scanner")
                Spacer()
                Button { phase = .processing } label: {
                    Label("Concluir", systemImage: "checkmark")
                        .font(.headline).padding(.horizontal, 22).frame(minHeight: 50)
                        .background(Color.hsAction, in: Capsule())
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
        }
    }

    private func review(room: CapturedRoom, plan: FloorPlan) -> some View {
        VStack(spacing: 16) {
            HStack {
                Button { confirmExit = true } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }.accessibilityLabel("Descartar e sair")
                Text("Revisar").font(.headline)
                Spacer()
                Picker("Visualização", selection: $previewPlan) {
                    Text("3D").tag(false)
                    Text("Planta").tag(true)
                }
                .pickerStyle(.segmented).frame(maxWidth: 164)
            }
            .padding(.horizontal, 20)
            ZStack {
                if previewPlan {
                    FloorPlanView(plan: plan, style: .dark, showObjects: true, showMeasures: true)
                } else {
                    ModelBackdrop()
                    DollhouseView(geometry: ScanGeometry(room: room), rotation: plan.rotation,
                                  edits: PlanEdits(), showFurniture: true)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 24)).padding(.horizontal, 12)
            VStack(alignment: .leading, spacing: 16) {
                Text(PlanFormat.summary(plan.measurements)).font(.headline.monospacedDigit())
                StatsRow(items: [(plan.walls.count, "Paredes"), (plan.doors.count, "Portas"),
                                 (plan.windows.count, "Janelas"), (plan.objects.count, "Objetos")])
                HStack {
                    Button("Refazer", action: nextRoom).frame(minHeight: 44)
                    Spacer()
                    Button("Salvar cômodo") { askName = true }
                        .buttonStyle(.borderedProminent).tint(.hsAction)
                }
                .controlSize(.large)
            }
            .padding(.horizontal, 22)
        }
        .padding(.vertical, 12)
        .background(Color.hsCanvas.ignoresSafeArea())
    }

    private var nextPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("\(savedName) salvo", systemImage: "checkmark.circle.fill")
                .font(.headline).lineLimit(2)
            Text("Atravesse a porta com a câmera ligada para manter os cômodos alinhados.")
                .font(.subheadline).foregroundStyle(.secondary)
            HStack {
                Button("Terminar") { dismiss() }.tint(.white)
                Spacer()
                Button("Próximo cômodo", action: nextRoom)
                    .buttonStyle(.borderedProminent).tint(.hsAction)
            }
            .controlSize(.large)
        }
        .padding(20).background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 24))
    }

    private var errorPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Captura incompleta").font(.headline)
            Text(failure).font(.subheadline)
            HStack {
                Button("Sair") { dismiss() }.tint(.white)
                Spacer()
                Button("Tentar novamente", action: nextRoom)
                    .buttonStyle(.borderedProminent).tint(.hsAction)
            }
        }
        .padding(20).background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 24))
    }

    private func receive(_ result: Result<CapturedRoom, Error>) {
        switch result {
        case .success(let room) where !room.walls.isEmpty:
            capturedRoom = room
            plan = FloorPlan(room: room)
            phase = .review
        case .success:
            failure = "Nenhuma parede detectada. Enquadre os cantos do cômodo com boa iluminação."
            phase = .failed
        case .failure(let error):
            failure = error.localizedDescription
            phase = .failed
        }
    }

    private func nextRoom() {
        capturedRoom = nil
        plan = nil
        hint = nil
        coaching = true
        previewPlan = false
        scanIndex += 1
        phase = .scanning
    }

    private func saveRoom() {
        guard let room = capturedRoom else { return }
        let trimmed = roomName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? "Cômodo \(store.rooms.count + 1)" : trimmed
        store.add(room, name: name, sessionID: session.id)
        savedName = name
        roomName = ""
        capturedRoom = nil
        plan = nil
        phase = .saved
    }
}

/// Orientação do começo do scan: o iPhone sobe e desce na tela.
private struct ScanCoachingView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var up = false

    var body: some View {
        VStack(spacing: 44) {
            Image(systemName: "iphone")
                .font(.system(size: 76, weight: .light))
                .offset(y: reduceMotion ? 0 : (up ? -26 : 26))
                .accessibilityHidden(true)
            Text("Aponte para uma parede e mova o iPhone devagar para cima e para baixo")
                .font(.headline)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 28).padding(.vertical, 48)
        .frame(maxWidth: 300)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 28))
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { up = true }
        }
    }
}
