#if canImport(AVFoundation) && canImport(UIKit)
import XCTest
import AVFoundation
@testable import KYCWidget

@MainActor
final class VideoRecorderTests: XCTestCase {

    private let bundleWithoutMicrophoneKey = Bundle(for: VideoRecorderTests.self)
    private var leftovers: [URL] = []

    override func tearDown() {
        leftovers.forEach { try? FileManager.default.removeItem(at: $0) }
        super.tearDown()
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func tempFile(_ ext: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("video-test-\(UUID().uuidString).\(ext)")
        leftovers.append(url)
        return url
    }

    private func makeRecording(seconds: Double = 2, bitsPerSecond: Int = 600_000) async throws -> URL {
        let url = tempFile("mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 480,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitsPerSecond],
        ])
        video.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 480, ty: 0)
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000,
        ])
        writer.add(video)
        writer.add(audio)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for index in 0..<Int(seconds * 10) {
            while !video.isReadyForMoreMediaData || !audio.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
            frames.append(noiseFrame(), withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 10))
            audio.append(tone(startingAt: index * 4_410, samples: 4_410))
        }
        video.markAsFinished()
        audio.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, String(describing: writer.error))
        return url
    }

    private func noiseFrame() -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 640, 480, kCVPixelFormatType_32BGRA, nil, &buffer)
        CVPixelBufferLockBaseAddress(buffer!, [])
        arc4random_buf(CVPixelBufferGetBaseAddress(buffer!)!, CVPixelBufferGetDataSize(buffer!))
        CVPixelBufferUnlockBaseAddress(buffer!, [])
        return buffer!
    }

    private func tone(startingAt first: Int, samples: Int) -> CMSampleBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44_100, channels: 1, interleaved: true)!
        let pcm = (0..<samples).map { Int16(8_000 * sin(Double(first + $0) * 0.06)) }
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: samples * 2, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: samples * 2, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        CMBlockBufferReplaceDataBytes(with: pcm, blockBuffer: block!, offsetIntoDestination: 0, dataLength: samples * 2)
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format.formatDescription, sampleCount: samples, presentationTimeStamp: CMTime(value: CMTimeValue(first), timescale: 44_100), packetDescriptions: nil, sampleBufferOut: &buffer)
        return buffer!
    }

    func test_reachingTheMinuteCapCountsAsSuccess() throws {
        let url = tempFile("mov")
        let cap = NSError(domain: AVFoundationErrorDomain, code: AVError.maximumDurationReached.rawValue, userInfo: [AVErrorRecordingSuccessfullyFinishedKey: true])
        XCTAssertEqual(try CameraSession.recordingResult(url: url, error: cap).get(), url)
        XCTAssertEqual(try CameraSession.recordingResult(url: url, error: nil).get(), url)
    }

    func test_anUnfinishedRecordingIsAFailure() {
        let url = tempFile("mov")
        for info in [[:], [AVErrorRecordingSuccessfullyFinishedKey: false]] as [[String: Any]] {
            let error = NSError(domain: AVFoundationErrorDomain, code: AVError.diskFull.rawValue, userInfo: info)
            XCTAssertThrowsError(try CameraSession.recordingResult(url: url, error: error).get())
        }
    }

    func test_microphoneIsNeverRequestedWithoutTheInfoPlistKey() {
        let answered = expectation(description: "answered")
        MediaPermissions.requestMicrophone(in: bundleWithoutMicrophoneKey) { granted in
            XCTAssertFalse(granted)
            answered.fulfill()
        }
        wait(for: [answered], timeout: 5)
    }

    func test_recorderExplainsTheMissingInfoPlistKey() {
        let recorder = VideoRecorder()
        recorder.open(in: bundleWithoutMicrophoneKey)
        XCTAssertEqual(recorder.stage, .blocked(VideoRecorder.microphoneNotSetUp))
    }

    func test_deniedPermissionsAreNamed() {
        XCTAssertNil(VideoRecorder.deniedMessage(camera: true, microphone: true))
        XCTAssertEqual(VideoRecorder.deniedMessage(camera: false, microphone: true), "Camera access is off. Turn it on in Settings to record your video.")
        XCTAssertEqual(VideoRecorder.deniedMessage(camera: true, microphone: false), "Microphone access is off. Turn it on in Settings to record your video.")
        XCTAssertEqual(VideoRecorder.deniedMessage(camera: false, microphone: false), "Camera and microphone access is off. Turn it on in Settings to record your video.")
    }

    func test_clockCountsUpToOneMinute() {
        XCTAssertEqual(VideoRecorder.clock(0), "0:00")
        XCTAssertEqual(VideoRecorder.clock(6.9999), "0:07")
        XCTAssertEqual(VideoRecorder.clock(60), "1:00")
        XCTAssertEqual(VideoRecorder.clock(75), "1:00")
    }

    func test_convertsToAnUprightMp4WithSound() async throws {
        let movie = try await makeRecording()
        let clip = try await VideoExporter.mp4(from: movie)
        leftovers.append(clip.url)
        XCTAssertEqual(clip.contentType, "video/mp4")
        XCTAssertEqual(clip.url.pathExtension, "mp4")
        let header = try Data(contentsOf: clip.url).prefix(12)
        XCTAssertEqual(String(decoding: header.dropFirst(4).prefix(4), as: UTF8.self), "ftyp")
        XCTAssertNotEqual(String(decoding: header.suffix(4), as: UTF8.self), "qt  ")
        let asset = AVURLAsset(url: clip.url)
        let video = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let videoFormat = try await XCTUnwrap(video.first).load(.formatDescriptions)
        let audioFormat = try await XCTUnwrap(audio.first).load(.formatDescriptions)
        XCTAssertEqual(videoFormat.first?.mediaSubType, .h264)
        XCTAssertEqual(audioFormat.first?.mediaSubType, .mpeg4AAC)
        let (size, transform) = try await video[0].load(.naturalSize, .preferredTransform)
        let shown = CGRect(origin: .zero, size: size).applying(transform)
        XCTAssertGreaterThan(shown.height, shown.width)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 2, accuracy: 0.2)
        XCTAssertFalse(exists(movie), "the raw recording must be deleted")
    }

    func test_aClipOverTheLimitIsRefusedAndDeleted() async throws {
        let movie = try await makeRecording(seconds: 1)
        let before = try mp4Files()
        do {
            _ = try await VideoExporter.mp4(from: movie, maxBytes: 1_000)
            XCTFail("an oversized clip must be refused")
        } catch {
            XCTAssertEqual(error.localizedDescription, "This video is over the 20 MB limit. Please record a shorter one.")
        }
        XCTAssertFalse(exists(movie))
        XCTAssertEqual(try mp4Files(), before)
    }

    func test_aClipThatIsTooLargeAsRecordedIsCompressed() async throws {
        let movie = try await makeRecording(bitsPerSecond: 12_000_000)
        let recorded = RecordedClip(url: movie, contentType: "video/quicktime").sizeBytes
        let clip = try await VideoExporter.mp4(from: movie, maxBytes: recorded / 2)
        leftovers.append(clip.url)
        XCTAssertLessThanOrEqual(clip.sizeBytes, recorded / 2)
    }

    private func mp4Files() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path).filter { $0.hasSuffix(".mp4") })
    }

    func test_aFinishedRecordingIsOfferedForReviewThenDeletedOnCancel() async throws {
        let recorder = VideoRecorder()
        await recorder.finish(.success(try await makeRecording(seconds: 1))).value
        XCTAssertEqual(recorder.stage, .review)
        let clip = try XCTUnwrap(recorder.clip)
        XCTAssertTrue(exists(clip.url))
        recorder.close()
        XCTAssertFalse(exists(clip.url))
    }

    func test_aUsedClipSurvivesClosingTheRecorder() async throws {
        let recorder = VideoRecorder()
        await recorder.finish(.success(try await makeRecording(seconds: 1))).value
        let clip = try XCTUnwrap(recorder.take())
        leftovers.append(clip.url)
        recorder.close()
        XCTAssertTrue(exists(clip.url))
    }

    func test_cancellingMidRecordingDeletesTheClipAndNeverReviewsIt() async throws {
        let movie = try await makeRecording(seconds: 1)
        let before = try mp4Files()
        let recorder = VideoRecorder()
        recorder.close()
        await recorder.finish(.success(movie)).value
        XCTAssertFalse(exists(movie))
        XCTAssertEqual(try mp4Files(), before)
        XCTAssertNil(recorder.take())
    }

    func test_aFailedRecordingAsksToRecordAgain() async {
        let recorder = VideoRecorder()
        await recorder.finish(.failure(AVError(.sessionNotRunning))).value
        XCTAssertEqual(recorder.stage, .failed("The video could not be recorded. Please try again."))
    }

    func test_opensWithTheFrontCameraMirrored() {
        let cameras = FakeCameras()
        let recorder = cameras.recorder()
        recorder.startCamera()
        XCTAssertEqual(cameras.opened, [.front])
        XCTAssertEqual(recorder.stage, .ready)
        XCTAssertTrue(recorder.mirrorsPreview)
        XCTAssertTrue(recorder.canSwitchCamera)
    }

    func test_switchingFlipsTheCameraAndOnlyTheFrontIsMirrored() {
        let cameras = FakeCameras()
        let recorder = cameras.recorder()
        recorder.startCamera()
        recorder.switchCamera()
        XCTAssertEqual(recorder.facing, .back)
        XCTAssertEqual(recorder.stage, .ready)
        XCTAssertFalse(recorder.mirrorsPreview)
        recorder.switchCamera()
        XCTAssertEqual(recorder.facing, .front)
        XCTAssertTrue(recorder.mirrorsPreview)
        XCTAssertEqual(cameras.opened, [.front, .back, .front])
    }

    func test_noSwitchingWithoutABackCamera() {
        let cameras = FakeCameras()
        let recorder = cameras.recorder(hasBackCamera: false)
        recorder.startCamera()
        XCTAssertEqual(recorder.stage, .ready)
        XCTAssertFalse(recorder.canSwitchCamera)
        recorder.switchCamera()
        XCTAssertEqual(cameras.opened, [.front])
    }

    func test_noSwitchingBeforeThePreviewIsLive() {
        XCTAssertFalse(FakeCameras().recorder().canSwitchCamera)
    }

    func test_noSwitchingWhileRecording() {
        let cameras = FakeCameras()
        let recorder = cameras.recorder()
        recorder.startCamera()
        recorder.record()
        XCTAssertEqual(recorder.stage, .recording)
        XCTAssertFalse(recorder.canSwitchCamera)
        recorder.switchCamera()
        XCTAssertEqual(cameras.opened, [.front])
    }

    func test_noSwitchingWhileFinishingReviewingOrFailed() async throws {
        let recorder = FakeCameras().recorder()
        recorder.startCamera()
        let finishing = recorder.finish(.success(try await makeRecording(seconds: 1)))
        XCTAssertEqual(recorder.stage, .processing)
        XCTAssertFalse(recorder.canSwitchCamera)
        await finishing.value
        XCTAssertEqual(recorder.stage, .review)
        XCTAssertFalse(recorder.canSwitchCamera)
        recorder.close()
        await recorder.finish(.failure(AVError(.sessionNotRunning))).value
        XCTAssertFalse(recorder.canSwitchCamera)
    }

    func test_retakeKeepsTheChosenCamera() async throws {
        let cameras = FakeCameras()
        let recorder = cameras.recorder()
        recorder.startCamera()
        recorder.switchCamera()
        await recorder.finish(.success(try await makeRecording(seconds: 1))).value
        recorder.retake()
        XCTAssertEqual(cameras.opened, [.front, .back, .back])
        XCTAssertEqual(recorder.facing, .back)
        XCTAssertEqual(recorder.stage, .ready)
    }

    func test_aBackCameraThatWillNotOpenReturnsToTheFront() {
        let cameras = FakeCameras(broken: [.back])
        let recorder = cameras.recorder()
        recorder.startCamera()
        recorder.switchCamera()
        XCTAssertEqual(cameras.opened, [.front, .back, .front])
        XCTAssertEqual(recorder.facing, .front)
        XCTAssertEqual(recorder.stage, .ready)
        XCTAssertTrue(recorder.mirrorsPreview)
    }

    func test_aFrontCameraThatWillNotOpenIsReported() {
        let cameras = FakeCameras(broken: [.front, .back])
        let recorder = cameras.recorder()
        recorder.startCamera()
        XCTAssertEqual(cameras.opened, [.front])
        guard case .blocked = recorder.stage else { return XCTFail("\(recorder.stage)") }
    }
}

@MainActor
private final class FakeCameras {
    private let broken: [CameraSession.Facing]
    private(set) var opened: [CameraSession.Facing] = []

    init(broken: [CameraSession.Facing] = []) { self.broken = broken }

    func recorder(hasBackCamera: Bool = true) -> VideoRecorder {
        VideoRecorder(hasBackCamera: hasBackCamera) { facing, done in
            self.opened.append(facing)
            done(self.broken.contains(facing) ? AVError(.deviceNotConnected) : nil)
        }
    }
}

@MainActor
final class VideoUploadTests: XCTestCase {

    private typealias Stub = FileUploadContentTypeTests.UploadStub
    private let field = WidgetField(id: "f1", name: "consentVideo", label: "Consent Video", kind: .video, required: true, kycType: "video_consent_x")
    private let session = KYCWidgetSession(config: KYCWidgetConfig(publicKey: "pk", userRef: "u", slug: "s", name: "n", levelSlug: "tier_1"))

    override func setUp() {
        super.setUp()
        URLProtocol.registerClass(Stub.self)
        Stub.uploadStatus = 200
    }

    override func tearDown() {
        URLProtocol.unregisterClass(Stub.self)
        super.tearDown()
    }

    private func clip() throws -> RecordedClip {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("upload-test-\(UUID().uuidString).mp4")
        try Data("bytes".utf8).write(to: url)
        return RecordedClip(url: url, contentType: "video/mp4")
    }

    func test_storesTheFileIdAndDeletesTheClip() async throws {
        let clip = try clip()
        let upload = VideoUpload()
        await upload.send(clip, field: field, session: session, api: FileUploadContentTypeTests.api())
        XCTAssertEqual(upload.phase, .idle)
        XCTAssertEqual(session.values["f1"]?.dictValue?["fileId"]?.stringValue, "file-1")
        XCTAssertNil(SectionValidator.validate(field: field, value: session.values["f1"]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: clip.url.path))
        XCTAssertEqual(Stub.requestedFile, "mp4")
        XCTAssertTrue(Stub.multipartBody.contains("\r\nContent-Type: video/mp4\r\n"))
    }

    func test_aFailedUploadKeepsTheClipForRetry() async throws {
        let clip = try clip()
        let upload = VideoUpload()
        Stub.uploadStatus = 500
        await upload.send(clip, field: field, session: session, api: FileUploadContentTypeTests.api())
        XCTAssertEqual(upload.phase, .failed("File upload failed (HTTP 500)."))
        XCTAssertNotNil(SectionValidator.validate(field: field, value: session.values["f1"]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: clip.url.path))
        Stub.uploadStatus = 200
        await upload.retry(field: field, session: session, api: FileUploadContentTypeTests.api())
        XCTAssertEqual(upload.phase, .idle)
        XCTAssertEqual(session.values["f1"]?.dictValue?["fileId"]?.stringValue, "file-1")
        XCTAssertFalse(FileManager.default.fileExists(atPath: clip.url.path))
    }

    func test_aNewClipReplacesTheFailedOne() async throws {
        let (first, second) = (try clip(), try clip())
        let upload = VideoUpload()
        Stub.uploadStatus = 500
        await upload.send(first, field: field, session: session, api: FileUploadContentTypeTests.api())
        await upload.send(second, field: field, session: session, api: FileUploadContentTypeTests.api())
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.url.path))
    }

    func test_leavingWithAFailedUploadDeletesTheClip() async throws {
        let clip = try clip()
        var upload: VideoUpload? = VideoUpload()
        Stub.uploadStatus = 500
        await upload?.send(clip, field: field, session: session, api: FileUploadContentTypeTests.api())
        upload = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: clip.url.path))
    }
}
#endif
