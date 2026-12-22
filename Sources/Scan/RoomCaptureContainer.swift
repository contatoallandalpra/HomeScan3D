import SwiftUI
import ARKit
import RoomPlan

/// A câmera e o RoomPlan compartilham uma sessão. O ARSCNView mostra a câmera
/// e o CoverageRenderer desenha por cima a malha, os contornos e o véu azul.
struct RoomCaptureContainer: UIViewRepresentable {
    let arSession: ARSession
    let scanIndex: Int
    let stopRequested: Bool
    let onHint: (String?) -> Void
    let onMeshWarning: (String?) -> Void
    /// O LiDAR começou a ler o cômodo (ou desistimos de esperar).
    let onReady: () -> Void
    let onFinished: (Result<CapturedRoom, Error>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        view.session = arSession
        view.scene = SCNScene()
        view.isOpaque = true
        view.backgroundColor = .black
        view.debugOptions = []
        view.autoenablesDefaultLighting = false
        view.automaticallyUpdatesLighting = false
        view.preferredFramesPerSecond = 60
        view.delegate = context.coordinator.coverage
        context.coordinator.start(self)
        return view
    }

    func updateUIView(_ view: ARSCNView, context: Context) {
        let coordinator = context.coordinator
        if coordinator.index != scanIndex {
            coordinator.start(self)
        } else if stopRequested {
            coordinator.finish()
        }
    }

    static func dismantleUIView(_ view: ARSCNView, coordinator: Coordinator) {
        view.delegate = nil
        coordinator.cancel()
        view.session.pause()
    }

    final class Coordinator: NSObject, RoomCaptureSessionDelegate {
        let coverage = CoverageRenderer()
        private(set) var index = -1
        private var capture: RoomCaptureSession?
        private var finishing = false
        private var buildTask: Task<Void, Never>?
        private var onHint: ((String?) -> Void)?
        private var onMeshWarning: ((String?) -> Void)?
        private var onReady: (() -> Void)?
        private var meshTimer: Timer?
        private var meshAttempts = 0
        private var meshWaitStart = Date()
        private var meshWarning: String?
        private var needsMeshReset = false
        private var onFinished: ((Result<CapturedRoom, Error>) -> Void)?

        func start(_ input: RoomCaptureContainer) {
            let first = index < 0
            let session = input.arSession
            index = input.scanIndex
            onFinished = input.onFinished
            onHint = input.onHint
            finishing = false
            onMeshWarning = input.onMeshWarning
            onReady = input.onReady
            // Cada cômodo recomeça sem a malha anterior, mas com o mesmo
            // referencial do mundo. O StructureBuilder depende dele.
            needsMeshReset = !first
            coverage.clearRoom()
            coverage.setVeilAllowed(true)
            let next = RoomCaptureSession(arSession: session)
            capture = next
            next.delegate = self
            coverage.setActive(true)
            next.run(configuration: RoomCaptureSession.Configuration())
            watchMesh()
        }

        // MARK: Malha do LiDAR

        /// Ao iniciar, o RoomPlan troca a configuração da ARSession e a malha
        /// se perde. Por isso ela é ligada depois do início, e conferida
        /// várias vezes por segundo, para as linhas não demorarem a surgir.
        private func watchMesh() {
            meshTimer?.invalidate()
            meshAttempts = 0
            meshWaitStart = Date()
            setMeshWarning(nil)
            let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.checkMesh() }
            RunLoop.main.add(timer, forMode: .common)
            meshTimer = timer
        }

        private func checkMesh() {
            guard !finishing, capture != nil else { return }
            enableMeshIfNeeded()
            let elapsed = Date().timeIntervalSince(meshWaitStart)
            // A orientação inicial fica ao menos 3 s, para dar tempo de ler.
            if (elapsed > 3 && coverage.hasSurfaces) || elapsed > 8 {
                onReady?()
                onReady = nil
            }
            if coverage.hasSurfaces {
                coverage.setVeilAllowed(true)
                setMeshWarning(nil)
            } else if elapsed > 8 {
                coverage.setVeilAllowed(false)
                setMeshWarning(meshIsOn
                    ? "O LiDAR está ligado, mas ainda não leu nenhuma superfície. Aponte para uma parede a 1 ou 2 metros."
                    : "A malha do LiDAR não ligou. O scan continua, sem as linhas finas e o azul.")
            }
        }

        private var meshIsOn: Bool {
            (capture?.arSession.configuration as? ARWorldTrackingConfiguration)?
                .sceneReconstruction.contains(.mesh) ?? false
        }

        private func enableMeshIfNeeded() {
            guard !finishing, let session = capture?.arSession,
                  needsMeshReset || !meshIsOn, meshAttempts < 10,
                  ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh),
                  let config = session.configuration?.copy() as? ARWorldTrackingConfiguration
            else { return }
            meshAttempts += 1
            config.sceneReconstruction = .mesh
            session.run(config, options: needsMeshReset ? [.resetSceneReconstruction] : [])
            needsMeshReset = false
        }

        private func setMeshWarning(_ message: String?) {
            guard meshWarning != message else { return }
            meshWarning = message
            // Pode ser chamado durante uma atualização do SwiftUI.
            DispatchQueue.main.async { [weak self] in self?.onMeshWarning?(message) }
        }

        func captureSession(_ session: RoomCaptureSession, didStartWith configuration: RoomCaptureSession.Configuration) {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.capture === session else { return }
                self.enableMeshIfNeeded()
            }
        }

        func captureSession(_ session: RoomCaptureSession, didUpdate room: CapturedRoom) {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.capture === session, !self.finishing else { return }
                self.coverage.show(room)
            }
        }

        func finish() {
            guard !finishing, let capture else { return }
            finishing = true
            meshTimer?.invalidate()
            setMeshWarning(nil)
            coverage.setActive(false)
            capture.stop(pauseARSession: false)
        }

        func cancel() {
            buildTask?.cancel()
            meshTimer?.invalidate()
            coverage.setActive(false)
            onFinished = nil
            onHint = nil
            onMeshWarning = nil
            onReady = nil
            capture?.delegate = nil
            if !finishing { capture?.stop(pauseARSession: true) }
            capture = nil
        }

        func captureSession(_ session: RoomCaptureSession, didProvide instruction: RoomCaptureSession.Instruction) {
            let message: String?
            switch instruction {
            case .turnOnLight: message = "Aumente a iluminação."
            case .slowDown: message = "Mova o iPhone mais devagar."
            case .moveCloseToWall: message = "Aproxime-se da parede."
            case .moveAwayFromWall: message = "Afaste-se um pouco da parede."
            case .lowTexture: message = "Aponte para um canto ou uma porta."
            default: message = nil
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.capture === session, !self.finishing else { return }
                self.onHint?(message)
            }
        }

        func captureSession(_ session: RoomCaptureSession, didEndWith data: CapturedRoomData, error: Error?) {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.capture === session else { return }
                self.coverage.setActive(false)
                self.finishing = true
                self.meshTimer?.invalidate()
                self.setMeshWarning(nil)
                self.capture?.delegate = nil
                self.capture = nil
                if let error {
                    self.onFinished?(.failure(error))
                    return
                }
                self.buildTask = Task { @MainActor [weak self] in
                    let result: Result<CapturedRoom, Error>
                    do {
                        let builder = RoomBuilder(options: [.beautifyObjects])
                        result = .success(try await builder.capturedRoom(from: data))
                    } catch {
                        result = .failure(error)
                    }
                    guard !Task.isCancelled else { return }
                    self?.onFinished?(result)
                }
            }
        }
    }
}
