import SwiftUI
import ARKit
import RoomPlan

/// Ponte entre o RoomCaptureView (UIKit) e o SwiftUI.
/// `scanIndex` muda a cada novo cômodo: o mesmo RoomCaptureView (e a mesma
/// ARSession) é reaproveitado, o que mantém os cômodos alinhados.
struct RoomCaptureContainer: UIViewRepresentable {
    let arSession: ARSession
    let scanIndex: Int
    let stopRequested: Bool
    let onFinished: (CapturedRoom) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinished: onFinished)
    }

    func makeUIView(context: Context) -> RoomCaptureView {
        // Reaproveita a mesma ARSession para manter os cômodos alinhados (iOS 17+).
        let view = RoomCaptureView(frame: .zero, arSession: arSession)
        view.delegate = context.coordinator
        context.coordinator.runningIndex = scanIndex
        view.captureSession.run(configuration: RoomCaptureSession.Configuration())
        return view
    }

    func updateUIView(_ uiView: RoomCaptureView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onFinished = onFinished
        if scanIndex != coordinator.runningIndex {
            // Próximo cômodo: volta a escanear na mesma sessão.
            coordinator.runningIndex = scanIndex
            coordinator.didStop = false
            uiView.captureSession.run(configuration: RoomCaptureSession.Configuration())
        } else if stopRequested && !coordinator.didStop {
            coordinator.didStop = true
            // pauseARSession: false mantém o rastreamento para o próximo cômodo.
            uiView.captureSession.stop(pauseARSession: false)
        }
    }

    static func dismantleUIView(_ uiView: RoomCaptureView, coordinator: Coordinator) {
        // Saindo do scanner: para tudo, inclusive câmera e LiDAR.
        if !coordinator.didStop {
            coordinator.didStop = true
            uiView.captureSession.stop(pauseARSession: true)
        } else {
            uiView.captureSession.arSession.pause()
        }
    }

    // Nome Objective-C estável, exigido para classes aninhadas que adotam NSCoding.
    @objc(HomeScan3DRoomCaptureCoordinator)
    final class Coordinator: NSObject, RoomCaptureViewDelegate {
        var didStop = false
        var runningIndex = 0
        var onFinished: (CapturedRoom) -> Void

        init(onFinished: @escaping (CapturedRoom) -> Void) {
            self.onFinished = onFinished
            super.init()
        }

        // RoomCaptureViewDelegate herda de NSCoding.
        required init?(coder: NSCoder) { return nil }
        func encode(with coder: NSCoder) {}

        func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool {
            true
        }

        func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
            if let error { print("RoomPlan: \(error)") }
            DispatchQueue.main.async { self.onFinished(processedResult) }
        }
    }
}
