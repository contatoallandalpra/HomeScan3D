import SwiftUI
import ARKit
import RoomPlan

/// A câmera e o RoomPlan compartilham uma sessão. O desenho fica a cargo
/// do ARSCNView para que o RoomPlan não trace retângulos sobre a imagem.
struct RoomCaptureContainer: UIViewRepresentable {
    let arSession: ARSession
    let scanIndex: Int
    let stopRequested: Bool
    let onHint: (String?) -> Void
    let onFinished: (Result<CapturedRoom, Error>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        view.session = arSession
        view.scene = SCNScene()
        view.debugOptions = []
        view.autoenablesDefaultLighting = false
        view.automaticallyUpdatesLighting = false
        view.preferredFramesPerSecond = 30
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
        private var onFinished: ((Result<CapturedRoom, Error>) -> Void)?

        func start(_ input: RoomCaptureContainer) {
            let first = index < 0
            let session = input.arSession
            index = input.scanIndex
            onFinished = input.onFinished
            onHint = input.onHint
            finishing = false
            // Reinicia a cobertura de cada cômodo sem zerar o referencial
            // do mundo. O StructureBuilder depende desse alinhamento.
            let config = (session.configuration?.copy() as? ARWorldTrackingConfiguration)
                ?? ARWorldTrackingConfiguration()
            if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
                config.sceneReconstruction = .mesh
            }
            session.run(config, options: first ? [] : [.resetSceneReconstruction])
            let next = RoomCaptureSession(arSession: session)
            capture = next
            next.delegate = self
            coverage.setActive(true)
            next.run(configuration: RoomCaptureSession.Configuration())
        }

        func finish() {
            guard !finishing, let capture else { return }
            finishing = true
            coverage.setActive(false)
            capture.stop(pauseARSession: false)
        }

        func cancel() {
            buildTask?.cancel()
            coverage.setActive(false)
            onFinished = nil
            onHint = nil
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
