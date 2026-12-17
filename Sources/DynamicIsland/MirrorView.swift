import SwiftUI
import AVFoundation

/// Зеркало: живое изображение с камеры (отзеркаленное), только пока вкладка открыта.
struct MirrorView: NSViewRepresentable {
    func makeNSView(context: Context) -> MirrorNSView { MirrorNSView() }
    func updateNSView(_ nsView: MirrorNSView, context: Context) {}
    static func dismantleNSView(_ nsView: MirrorNSView, coordinator: ()) { nsView.stop() }
}

final class MirrorNSView: NSView {
    private let session = AVCaptureSession()
    private let preview: AVCaptureVideoPreviewLayer
    private let queue = DispatchQueue(label: "dynamicisland.mirror")

    override init(frame: NSRect) {
        preview = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: frame)
        wantsLayer = true
        preview.videoGravity = .resizeAspectFill
        // Как в зеркале: отражаем по горизонтали.
        preview.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))
        layer?.addSublayer(preview)
        layer?.backgroundColor = NSColor.black.cgColor

        AVCaptureDevice.requestAccess(for: .video) { [weak self] ok in
            guard ok, let self else { return }
            self.queue.async {
                guard let cam = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: cam),
                      self.session.canAddInput(input) else { return }
                self.session.sessionPreset = .medium
                self.session.addInput(input)
                self.session.startRunning()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        preview.frame = bounds
    }

    func stop() {
        queue.async { [session] in session.stopRunning() }
    }
}
