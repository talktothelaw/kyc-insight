#if canImport(UIKit) && canImport(AVFoundation)
import AVFoundation
import UIKit

enum VideoRecordingError: LocalizedError {
    case notRecorded, tooLarge

    var errorDescription: String? {
        switch self {
        case .notRecorded: return "The video could not be recorded. Please try again."
        case .tooLarge:    return "This video is over the 20 MB limit. Please record a shorter one."
        }
    }
}

enum VideoExporter {
    static let maxBytes = 20_000_000

    static func mp4(from movie: URL, maxBytes: Int = maxBytes) async throws -> RecordedClip {
        defer { try? FileManager.default.removeItem(at: movie) }
        var problem = VideoRecordingError.notRecorded
        for preset in [AVAssetExportPresetPassthrough, AVAssetExportPresetMediumQuality] {
            guard let export = AVAssetExportSession(asset: AVURLAsset(url: movie), presetName: preset),
                  export.supportedFileTypes.contains(.mp4) else { continue }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("kyc-\(UUID().uuidString).mp4")
            let clip = RecordedClip(url: url, contentType: "video/mp4")
            export.outputURL = url
            export.outputFileType = .mp4
            export.shouldOptimizeForNetworkUse = true
            await export.export()
            if export.status == .completed {
                if clip.sizeBytes <= maxBytes { return clip }
                problem = .tooLarge
            }
            try? FileManager.default.removeItem(at: url)
        }
        throw problem
    }
}

@available(iOS 15.0, *)
@MainActor
final class VideoRecorder: ObservableObject {

    enum Stage: Equatable {
        case preparing, ready, recording, processing, review
        case failed(String)
        case blocked(String)
    }

    static let maxSeconds = 60
    static let microphoneNotSetUp = "This app is not set up to use the microphone, so it cannot record your video. Please contact the app's support team."

    let camera = CameraSession()
    @Published private(set) var stage: Stage = .preparing
    @Published private(set) var startedAt: Date?
    @Published private(set) var facing: CameraSession.Facing = .front
    private(set) var clip: RecordedClip?
    private var closed = false
    private let hasBackCamera: Bool
    private let configure: (CameraSession.Facing, @escaping (Error?) -> Void) -> Void

    var canSwitchCamera: Bool { stage == .ready && hasBackCamera }
    var mirrorsPreview: Bool { facing == .front }

    init(
        hasBackCamera: Bool = CameraSession.device(for: .back) != nil,
        configure: ((CameraSession.Facing, @escaping (Error?) -> Void) -> Void)? = nil
    ) {
        let session = camera
        self.hasBackCamera = hasBackCamera
        self.configure = configure ?? { session.configure(mode: .video, facing: $0, completion: $1) }
    }

    deinit {
        if let clip { try? FileManager.default.removeItem(at: clip.url) }
    }

    func open(in bundle: Bundle = .main) {
        guard stage == .preparing else { return }
        guard MediaPermissions.declaresMicrophoneUse(in: bundle) else {
            stage = .blocked(Self.microphoneNotSetUp)
            return
        }
        MediaPermissions.requestCamera { camera in
            MediaPermissions.requestMicrophone(in: bundle) { microphone in
                if let message = Self.deniedMessage(camera: camera, microphone: microphone) {
                    self.stage = .blocked(message)
                } else {
                    self.startCamera()
                }
            }
        }
    }

    func record() {
        guard stage == .ready else { return }
        stage = .recording
        camera.startRecording(
            maxSeconds: Self.maxSeconds,
            onStart: { self.startedAt = Date() },
            completion: { self.finish($0) }
        )
    }

    func stopRecording() {
        guard startedAt != nil else { return }
        stage = .processing
        camera.stopRecording()
    }

    @discardableResult
    func finish(_ result: Result<URL, Error>) -> Task<Void, Never> {
        startedAt = nil
        stage = .processing
        camera.stop()
        return Task {
            do {
                clip = try await VideoExporter.mp4(from: result.get())
                stage = .review
                if closed { discardClip() }
            } catch {
                stage = .failed((error as? VideoRecordingError ?? .notRecorded).localizedDescription)
            }
        }
    }

    func retake() {
        discardClip()
        startCamera()
    }

    func take() -> RecordedClip? {
        guard let clip else { return nil }
        self.clip = nil
        stage = .preparing
        return clip
    }

    func close() {
        closed = true
        discardClip()
        camera.stop()
    }

    func switchCamera() {
        guard canSwitchCamera else { return }
        facing = facing == .front ? .back : .front
        startCamera()
    }

    func startCamera() {
        guard !closed else { return }
        stage = .preparing
        configure(facing) { error in
            if error != nil, self.facing == .back {
                self.facing = .front
                self.startCamera()
            } else {
                self.stage = error.map { .blocked($0.localizedDescription) } ?? .ready
            }
        }
    }

    private func discardClip() {
        guard let clip = take() else { return }
        try? FileManager.default.removeItem(at: clip.url)
    }

    static func deniedMessage(camera: Bool, microphone: Bool) -> String? {
        let denied: String
        switch (camera, microphone) {
        case (true, true):   return nil
        case (false, true):  denied = "Camera"
        case (true, false):  denied = "Microphone"
        case (false, false): denied = "Camera and microphone"
        }
        return "\(denied) access is off. Turn it on in Settings to record your video."
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let whole = min(max(Int(seconds.rounded()), 0), maxSeconds)
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}
#endif
