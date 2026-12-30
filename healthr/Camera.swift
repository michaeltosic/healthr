import SwiftUI
import AVFoundation

/// Takes the meal photo and reads barcodes. Nothing goes to the Photos app.
final class Camera: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate, AVCaptureMetadataOutputObjectsDelegate {
    static var available: Bool { AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil }

    let session = AVCaptureSession()
    @Published var denied = false
    var photo: (Data) -> Void = { _ in }
    var failed: (Error) -> Void = { _ in }
    var barcode: (String) -> Void = { _ in }
    private let output = AVCapturePhotoOutput()
    private let codes = AVCaptureMetadataOutput()
    // Starting and stopping block, so they stay off the main thread and in order.
    private let queue = DispatchQueue(label: "org.healthr.camera")
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var last: String?

    func start() {
        AVCaptureDevice.requestAccess(for: .video) { allowed in
            DispatchQueue.main.async { self.denied = !allowed }
            guard allowed else { return }
            self.queue.async {
                if self.session.inputs.isEmpty { self.configure() }
                self.last = nil
                self.session.startRunning()
            }
        }
    }

    func stop() {
        queue.async { self.session.stopRunning() }
    }

    func capture() {
        queue.async {
            guard self.session.isRunning else { return }
            if let angle = self.rotation?.videoRotationAngleForHorizonLevelCapture {
                self.output.connection(with: .video)?.videoRotationAngle = angle
            }
            self.output.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
        }
    }

    private func configure() {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device) else { return }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        guard session.canAddInput(input), session.canAddOutput(output), session.canAddOutput(codes) else { return }
        session.addInput(input)
        session.addOutput(output)
        session.addOutput(codes)
        codes.setMetadataObjectsDelegate(self, queue: .main)
        codes.metadataObjectTypes = [.ean8, .ean13, .upce, .itf14].filter(codes.availableMetadataObjectTypes.contains)
        rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = photo.fileDataRepresentation()
        DispatchQueue.main.async {
            if let data { self.photo(data) } else { self.failed(error ?? CocoaError(.fileReadUnknown)) }
        }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard let code = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        // The same package stays in view for many frames.
        queue.async {
            guard code != self.last else { return }
            self.last = code
            DispatchQueue.main.async { self.barcode(code) }
        }
    }
}

struct CameraView: UIViewRepresentable {
    let session: AVCaptureSession

    final class Preview: UIView {
        override static var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        override func layoutSubviews() {
            super.layoutSubviews()
            let angle: CGFloat
            switch window?.windowScene?.effectiveGeometry.interfaceOrientation {
            case .landscapeLeft: angle = 180
            case .landscapeRight: angle = 0
            case .portraitUpsideDown: angle = 270
            default: angle = 90
            }
            if let connection = preview.connection, connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        }
    }

    func makeUIView(context: Context) -> Preview {
        let view = Preview()
        view.preview.session = session
        view.preview.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ view: Preview, context: Context) { view.setNeedsLayout() }
}
