import SwiftUI
import ARKit
import RoomPlan

/// Ponte entre o RoomCaptureView (UIKit) e o SwiftUI.
struct RoomCaptureContainer: UIViewRepresentable {
    let arSession: ARSession
    let stopRequested: Bool
    let onFinished: (CapturedRoom) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinished: onFinished)
    }

    func makeUIView(context: Context) -> RoomCaptureView {
        // Reaproveita a mesma ARSession para manter os cômodos alinhados (iOS 17+).
        let view = RoomCaptureView(frame: .zero, arSession: arSession)
        view.delegate = context.coordinator
        view.captureSession.run(configuration: RoomCaptureSession.Configuration())
        return view
    }

    func updateUIView(_ uiView: RoomCaptureView, context: Context) {
        if stopRequested && !context.coordinator.didStop {
            context.coordinator.didStop = true
            // pauseARSession: false mantém o rastreamento para o próximo cômodo.
            uiView.captureSession.stop(pauseARSession: false)
        }
    }

    static func dismantleUIView(_ uiView: RoomCaptureView, coordinator: Coordinator) {
        if !coordinator.didStop {
            coordinator.didStop = true
            uiView.captureSession.stop(pauseARSession: false)
        }
    }

    // Nome Objective-C estável, exigido para classes aninhadas que adotam NSCoding.
    @objc(HomeScan3DRoomCaptureCoordinator)
    final class Coordinator: NSObject, RoomCaptureViewDelegate {
        var didStop = false
        private let onFinished: (CapturedRoom) -> Void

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
