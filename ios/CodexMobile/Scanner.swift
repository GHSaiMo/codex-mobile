// Camera implementation adapted from Multigravity. See ../Multigravity-LICENSE.txt.
import SwiftUI
import AVFoundation

struct QRCameraRepresentable: UIViewControllerRepresentable {
    var isPaused: Bool = false
    let onCodeDetected: (PairingCode) -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        let controller = QRScannerViewController()
        controller.onCodeDetected = onCodeDetected
        controller.setScanningPaused(isPaused)
        return controller
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {
        uiViewController.onCodeDetected = onCodeDetected
        uiViewController.setScanningPaused(isPaused)
    }
}

private final class CaptureSessionRunner: @unchecked Sendable {
    private let queue = DispatchQueue(label: "codexmobile.camera", qos: .userInitiated)
    private var shouldBeRunning = false
    let session: AVCaptureSession

    init(session: AVCaptureSession) {
        self.session = session
    }

    func setRunning(_ running: Bool) {
        queue.async {
            self.shouldBeRunning = running
            if running {
                if !self.session.isRunning {
                    self.session.startRunning()
                }
            } else if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }
}

final class QRScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCodeDetected: ((PairingCode) -> Void)?

    private var sessionRunner: CaptureSessionRunner?
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private var hasDetectedCode = false
    private var isScanningPaused = false

    func setScanningPaused(_ paused: Bool) {
        let wasPaused = isScanningPaused
        isScanningPaused = paused
        if wasPaused && !paused {
            hasDetectedCode = false
        }
    }

    deinit {
        rotationObservation?.invalidate()
        sessionRunner?.setRunning(false)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupCaptureSession()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        if let angle = rotationCoordinator?.videoRotationAngleForHorizonLevelPreview {
            applyPreviewRotation(angle)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        hasDetectedCode = false
        sessionRunner?.setRunning(true)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        sessionRunner?.setRunning(false)
    }

    private func setupCaptureSession() {
        let session = AVCaptureSession()
        let runner = CaptureSessionRunner(session: session)
        sessionRunner = runner

        guard let device = AVCaptureDevice.default(for: .video) else { return }
        guard let input = try? AVCaptureDeviceInput(device: device) else { return }
        if session.canAddInput(input) {
            session.addInput(input)
        }

        let metadataOutput = AVCaptureMetadataOutput()
        if session.canAddOutput(metadataOutput) {
            session.addOutput(metadataOutput)
            metadataOutput.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
            metadataOutput.metadataObjectTypes = [.qr]
        }

        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        view.layer.addSublayer(preview)
        previewLayer = preview

        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview)
        rotationCoordinator = coordinator
        applyPreviewRotation(coordinator.videoRotationAngleForHorizonLevelPreview)
        rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self] _, change in
            guard let angle = change.newValue else { return }
            DispatchQueue.main.async { [weak self] in
                self?.applyPreviewRotation(angle)
            }
        }

        runner.setRunning(true)
    }

    private func applyPreviewRotation(_ angle: CGFloat) {
        guard let connection = previewLayer?.connection,
              connection.isVideoRotationAngleSupported(angle) else {
            return
        }
        connection.videoRotationAngle = angle
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !isScanningPaused, !hasDetectedCode else { return }
        let values = metadataObjects.compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }
        guard !values.isEmpty else { return }
        let result = PairingCode.select(values)
        if case .invitation = result { hasDetectedCode = true }
        onCodeDetected?(result)
    }
}
