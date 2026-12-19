import AVFoundation
import SwiftUI
import UIKit

final class Camera: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "kadrik.camera")
    private let output = AVCapturePhotoOutput()
    private var completion: ((Result<Data, Error>) -> Void)?
    @Published var available = false
    @Published var issue: String?

    func start(front: Bool) async {
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
        }
        guard !Task.isCancelled else { return }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            await MainActor.run { issue = "Разреши доступ к камере в настройках iPad или добавь фото." }
            return
        }
        queue.async { [self] in
            do {
                if session.isRunning { session.stopRunning() }
                guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: front ? .front : .back)
                else { throw StudioError("Камера недоступна.") }
                let input = try AVCaptureDeviceInput(device: device)
                session.beginConfiguration()
                for old in session.inputs { session.removeInput(old) }
                if session.canSetSessionPreset(.hd1920x1080) { session.sessionPreset = .hd1920x1080 }
                else { session.sessionPreset = .high }
                guard session.canAddInput(input) else {
                    session.commitConfiguration()
                    throw StudioError("Не удалось подключить камеру.")
                }
                session.addInput(input)
                if session.outputs.isEmpty {
                    guard session.canAddOutput(output) else {
                        session.commitConfiguration()
                        throw StudioError("Не удалось включить съёмку.")
                    }
                    session.addOutput(output)
                }
                session.commitConfiguration()
                session.startRunning()
                let running = session.isRunning
                DispatchQueue.main.async {
                    self.available = running
                    self.issue = running ? nil : "Камера занята. Закрой другие приложения с камерой."
                }
            } catch {
                DispatchQueue.main.async { self.issue = error.localizedDescription }
            }
        }
    }
    func stop() {
        DispatchQueue.main.async { self.available = false }
        queue.async { [self] in if session.isRunning { session.stopRunning() } }
    }
    func capture(orientation: AVCaptureVideoOrientation) async throws -> Data {
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Data, Error>) in
            queue.async { [self] in
                guard session.isRunning, completion == nil, let link = output.connection(with: .video) else {
                    reply.resume(throwing: StudioError("Камера ещё не готова."))
                    return
                }
                if link.isVideoOrientationSupported { link.videoOrientation = orientation }
                if link.isVideoMirroringSupported {
                    link.automaticallyAdjustsVideoMirroring = false
                    link.isVideoMirrored = false
                }
                let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
                settings.photoQualityPrioritization = .speed
                completion = { reply.resume(with: $0) }
                output.capturePhoto(with: settings, delegate: self)
            }
        }
    }
    private func finish(_ result: Result<Data, Error>) {
        queue.async { [self] in
            let callback = completion
            completion = nil
            callback?(result)
        }
    }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let data = photo.fileDataRepresentation(), error == nil { finish(.success(data)) }
        else { finish(.failure(error ?? Pictures.missing)) }
    }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        if let error { finish(.failure(error)) }
    }
}

@MainActor func cameraOrientation(_ scene: UIWindowScene?) -> AVCaptureVideoOrientation {
    switch scene?.interfaceOrientation {
    case .landscapeLeft: return .landscapeLeft
    case .landscapeRight: return .landscapeRight
    case .portraitUpsideDown: return .portraitUpsideDown
    default: return .portrait
    }
}

final class LiveView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let link = preview.connection else { return }
        if link.isVideoOrientationSupported { link.videoOrientation = cameraOrientation(window?.windowScene) }
        if link.isVideoMirroringSupported {
            link.automaticallyAdjustsVideoMirroring = false
            link.isVideoMirrored = false
        }
    }
}

struct CameraScreen: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> LiveView {
        let v = LiveView()
        v.preview.videoGravity = .resizeAspect
        v.preview.session = session
        return v
    }
    func updateUIView(_ uiView: LiveView, context: Context) { uiView.setNeedsLayout() }
}

enum Movie {
    static func export(_ film: Film, library: Library, height: Int, url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard film.ticks > 0 else { throw StudioError("Добавь хотя бы один кадр.") }
        let width = height * 16 / 9
        try library.requireRoom(Int64(film.ticks) * 1_000_000 / Int64(film.fps))
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: height == 720 ? 4_000_000 : 7_000_000, AVVideoExpectedSourceFrameRateKey: film.fps]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attrs)
        let failure = StudioError("Не удалось записать MP4. Проверь место или попробуй 720p.")
        guard writer.canAdd(input) else { throw failure }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? failure }
        writer.startSession(atSourceTime: .zero)
        var finished = false
        defer {
            if !finished {
                if writer.status == .writing { writer.cancelWriting() }
                try? FileManager.default.removeItem(at: url)
            }
        }
        guard let pool = adapter.pixelBufferPool else { throw failure }
        var tick: Int64 = 0
        for frame in film.frames {
            try Task.checkCancellation()
            let image = try Pictures.image(library.file(film.id, frame.image), maxSide: width)
            for _ in 0..<frame.hold {
                var waited = 0
                while !input.isReadyForMoreMediaData {
                    if writer.status != .writing || waited > 3000 { throw writer.error ?? failure }
                    try await Task.sleep(nanoseconds: 5_000_000)
                    waited += 1
                }
                try Task.checkCancellation()
                let time = CMTime(value: tick, timescale: Int32(film.fps))
                try autoreleasepool {
                    var item: CVPixelBuffer?
                    guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &item) == kCVReturnSuccess, let buffer = item else { throw failure }
                    try draw(image, into: buffer, width: width, height: height)
                    guard adapter.append(buffer, withPresentationTime: time) else { throw writer.error ?? failure }
                }
                tick += 1
            }
            progress(Double(tick)/Double(film.ticks))
        }
        writer.endSession(atSourceTime: CMTime(value: tick, timescale: Int32(film.fps)))
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? failure }
        finished = true
    }
    private static func draw(_ image: CGImage, into buffer: CVPixelBuffer, width: Int, height: Int) throws {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: Pictures.space, bitmapInfo: format) else { throw Pictures.missing }
        let w = CGFloat(width), h = CGFloat(height)
        ctx.setFillColor(UIColor.black.cgColor)
        ctx.fill(CGRect(x: 0,y: 0,width: w,height: h))
        let scale = min(w/CGFloat(image.width),h/CGFloat(image.height))
        let a = CGFloat(image.width)*scale, b = CGFloat(image.height)*scale
        ctx.draw(image,in: CGRect(x:(w-a)/2,y:(h-b)/2,width:a,height:b))
    }
}
