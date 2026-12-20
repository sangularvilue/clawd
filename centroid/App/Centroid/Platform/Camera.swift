import AVFoundation
import Observation
import SwiftUI
import UIKit

/// The back camera for photographing targets. Denying access leaves Photos import working.
@MainActor
@Observable
final class Camera {
    enum Status: Equatable {
        case idle, denied, unavailable, ready
    }

    private(set) var status: Status = .idle
    private(set) var isCapturing = false
    let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "centroid.camera")
    @ObservationIgnored private var inFlight: PhotoCaptureDelegate?
    @ObservationIgnored private var configured = false

    func start() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                status = .denied
                return
            }
        case .denied, .restricted:
            status = .denied
            return
        default:
            break
        }
        if !configured {
            guard configure() else {
                status = .unavailable
                return
            }
            configured = true
        }
        status = .ready
        let session = self.session
        queue.async {
            if !session.isRunning { session.startRunning() }
        }
    }

    func stop() {
        let session = self.session
        queue.async {
            if session.isRunning { session.stopRunning() }
        }
    }

    private func configure() -> Bool {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        guard session.canAddInput(input), session.canAddOutput(output) else { return false }
        session.addInput(input)
        session.addOutput(output)
        output.maxPhotoQualityPrioritization = .quality
        if let connection = output.connection(with: .video), connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        return true
    }

    /// Takes a photo and returns the encoded original exactly as the camera produced it.
    func capture() async -> Data? {
        guard status == .ready, !isCapturing, session.isRunning else { return nil }
        isCapturing = true
        defer { isCapturing = false }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            let settings = AVCapturePhotoSettings()
            settings.photoQualityPrioritization = .quality
            let delegate = PhotoCaptureDelegate { data in
                continuation.resume(returning: data)
            }
            inFlight = delegate
            output.capturePhoto(with: settings, delegate: delegate)
        }
    }
}

final class PhotoCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate {
    private var completion: ((Data?) -> Void)?

    init(completion: @escaping (Data?) -> Void) {
        self.completion = completion
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        completion?(error == nil ? photo.fileDataRepresentation() : nil)
        completion = nil
    }

    /// Always called last, so a capture that produced no photo still finishes.
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        completion?(nil)
        completion = nil
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspect
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}
}
