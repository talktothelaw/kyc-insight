#if canImport(SwiftUI) && canImport(UIKit) && canImport(AVKit)
import SwiftUI
import UIKit
import AVKit

@available(iOS 15.0, *)
struct VideoFieldView: View {
    let field: WidgetField
    @ObservedObject var session: KYCWidgetSession

    @StateObject private var upload = VideoUpload()
    @State private var showRecorder = false

    private var statement: String? {
        let text = field.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    private var isUploaded: Bool { session.values[field.id]?.dictValue?["fileId"] != nil }

    private var uploadError: String? {
        if case .failed(let message) = upload.phase { return message }
        return nil
    }

    private var api: FileUploadAPI {
        FileUploadAPI(client: GraphQLClient(endpoint: session.config.gqlEndpoint, publicKey: session.config.publicKey))
    }

    var body: some View {
        FieldShell(
            label: field.label,
            required: field.required,
            helper: nil,
            error: session.fieldErrors[field.id] ?? uploadError
        ) {
            VStack(alignment: .leading, spacing: 10) {
                if let statement {
                    FieldBox { StatementText(statement: statement) }
                }
                Button {
                    if uploadError != nil {
                        Task { await upload.retry(field: field, session: session, api: api) }
                    } else {
                        showRecorder = true
                    }
                } label: {
                    FieldBox { statusRow }
                }
                .buttonStyle(.plain)
                .disabled(upload.phase == .uploading)
                if uploadError != nil {
                    Button("Record again") { showRecorder = true }
                        .font(.system(size: 13, weight: .semibold))
                }
            }
        }
        .fullScreenCover(isPresented: $showRecorder) {
            VideoRecorderSheet(statement: statement) { clip in
                showRecorder = false
                Task { await upload.send(clip, field: field, session: session, api: api) }
            } onCancel: {
                showRecorder = false
            }
        }
    }

    private var statusRow: some View {
        let status = self.status
        return HStack(spacing: 10) {
            Group {
                if upload.phase == .uploading {
                    ProgressView()
                } else {
                    Image(systemName: status.icon).foregroundColor(status.tint)
                }
            }
            .font(.system(size: 14, weight: .semibold))
            .frame(width: 28, height: 28)
            .background(status.tint.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(status.title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.primary)
                Text(status.detail)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
    }

    private var status: (icon: String, tint: Color, title: String, detail: String) {
        switch upload.phase {
        case .uploading:
            return ("video", KYCBrand.primary, "Uploading video…", "Please wait for this to finish.")
        case .failed:
            return ("exclamationmark.triangle.fill", .red, "Upload failed", "Tap to try again")
        case .idle where isUploaded:
            return ("checkmark.seal.fill", .green, "Video uploaded", "Tap to record again")
        case .idle:
            return ("video", KYCBrand.primary, "Record video", "With sound, up to 1 minute")
        }
    }
}

@available(iOS 15.0, *)
@MainActor
final class VideoUpload: ObservableObject {
    enum Phase: Equatable { case idle, uploading, failed(String) }

    @Published private(set) var phase: Phase = .idle
    private var clip: RecordedClip?

    deinit {
        if let clip { try? FileManager.default.removeItem(at: clip.url) }
    }

    func send(_ newClip: RecordedClip, field: WidgetField, session: KYCWidgetSession, api: FileUploadAPI) async {
        discardClip()
        clip = newClip
        await retry(field: field, session: session, api: api)
    }

    func retry(field: WidgetField, session: KYCWidgetSession, api: FileUploadAPI) async {
        guard let clip, phase != .uploading else { return }
        phase = .uploading
        session.setValue(.string(""), for: field.id)
        do {
            let data = try Data(contentsOf: clip.url)
            let name = clip.url.lastPathComponent
            let result = try await api.upload(
                data: data,
                fileName: name,
                mimeType: clip.contentType,
                processToken: session.schema?.processToken ?? "",
                kycType: field.kycType ?? session.currentSection?.providerType ?? "",
                fieldName: field.name,
                fileType: .mp4
            )
            session.setValue(.object([
                "fileId":   .string(result.fileId),
                "uploaded": .bool(true),
                "name":     .string(name),
                "mime":     .string(clip.contentType),
                "size":     .number(Double(data.count)),
            ]), for: field.id)
            discardClip()
            phase = .idle
        } catch {
            phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private func discardClip() {
        if let clip { try? FileManager.default.removeItem(at: clip.url) }
        clip = nil
    }
}

@available(iOS 15.0, *)
private struct StatementText: View {
    let statement: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Read this out loud in your video")
                .font(.system(size: 12, weight: .semibold))
                .opacity(0.7)
            Text(statement)
                .font(.system(size: 15))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@available(iOS 15.0, *)
struct VideoRecorderSheet: View {
    let statement: String?
    let onUse: (RecordedClip) -> Void
    let onCancel: () -> Void

    @StateObject private var recorder = VideoRecorder()
    @State private var hostKeepsScreenOn = false
    @State private var statementHeight: CGFloat = 0

    private var isLive: Bool { recorder.stage == .ready || recorder.stage == .recording }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if isLive {
                CameraPreviewView(session: recorder.camera.session, mirrored: recorder.mirrorsPreview).ignoresSafeArea()
            }
            VStack(spacing: 16) {
                topBar
                content
            }
            .padding(16)
        }
        .foregroundColor(.white)
        .onAppear {
            hostKeepsScreenOn = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            recorder.open()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = hostKeepsScreenOn
            if recorder.clip == nil { recorder.close() }
        }
    }

    private func cancel() {
        recorder.close()
        onCancel()
    }

    private var topBar: some View {
        HStack {
            Button(action: cancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .background(Color.black.opacity(0.55))
                    .clipShape(Circle())
            }
            .accessibilityLabel("Cancel recording")
            Spacer()
            if isLive { timer }
        }
    }

    private var timer: some View {
        TimelineView(.periodic(from: recorder.startedAt ?? Date(), by: 1)) { context in
            let elapsed = recorder.startedAt.map { context.date.timeIntervalSince($0) } ?? 0
            HStack(spacing: 6) {
                Circle()
                    .fill(recorder.startedAt == nil ? Color.white.opacity(0.5) : .red)
                    .frame(width: 8, height: 8)
                Text("\(VideoRecorder.clock(elapsed)) / \(VideoRecorder.clock(TimeInterval(VideoRecorder.maxSeconds)))")
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.black.opacity(0.55))
            .clipShape(Capsule())
        }
    }

    @ViewBuilder
    private var content: some View {
        switch recorder.stage {
        case .preparing:
            progress("Starting camera…")
        case .processing:
            progress("Preparing your video…")
        case .ready, .recording:
            if let statement { statementPanel(statement) }
            Spacer()
            recordButton
                .frame(maxWidth: .infinity)
                .overlay(alignment: .trailing) {
                    if recorder.canSwitchCamera { switchCameraButton }
                }
        case .review:
            if let clip = recorder.clip { ClipPlayer(url: clip.url) }
            HStack(spacing: 12) {
                Button("Retake") { recorder.retake() }
                    .buttonStyle(.bordered)
                    .tint(.white)
                Button("Use video") {
                    if let clip = recorder.take() { onUse(clip) }
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        case .failed(let message):
            notice(message, action: "Record again") { recorder.retake() }
        case .blocked(let message):
            notice(message, action: "Close", perform: cancel)
        }
    }

    private func statementPanel(_ statement: String) -> some View {
        ScrollView {
            StatementText(statement: statement)
                .padding(12)
                .background(GeometryReader { proxy in
                    Color.clear
                        .onAppear { statementHeight = proxy.size.height }
                        .onChange(of: proxy.size.height) { statementHeight = $0 }
                })
        }
        .frame(height: min(statementHeight, 200))
        .background(Color.black.opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var recordButton: some View {
        let isRecording = recorder.stage == .recording
        return Button {
            isRecording ? recorder.stopRecording() : recorder.record()
        } label: {
            Circle()
                .strokeBorder(Color.white, lineWidth: 4)
                .frame(width: 72, height: 72)
                .overlay(
                    RoundedRectangle(cornerRadius: isRecording ? 6 : 30)
                        .fill(Color.red)
                        .frame(width: isRecording ? 30 : 58, height: isRecording ? 30 : 58)
                )
        }
        .accessibilityLabel(isRecording ? "Stop recording" : "Start recording")
    }

    private var switchCameraButton: some View {
        Button { recorder.switchCamera() } label: {
            Image(systemName: "arrow.triangle.2.circlepath.camera")
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 52, height: 52)
                .background(Color.black.opacity(0.55))
                .clipShape(Circle())
        }
        .accessibilityLabel("Switch camera")
    }

    private func progress(_ text: String) -> some View {
        VStack(spacing: 12) {
            ProgressView().tint(.white)
            Text(text)
        }
        .frame(maxHeight: .infinity)
    }

    private func notice(_ message: String, action: String, perform: @escaping () -> Void) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "video.slash").font(.system(size: 36))
            Text(message)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
            Button(action, action: perform).buttonStyle(.borderedProminent)
        }
        .frame(maxHeight: .infinity)
    }
}

@available(iOS 15.0, *)
private struct ClipPlayer: View {
    let url: URL
    @State private var player: AVPlayer?

    var body: some View {
        VideoPlayer(player: player)
            .onAppear {
                try? AVAudioSession.sharedInstance().setCategory(.playback)
                if player == nil { player = AVPlayer(url: url) }
                player?.play()
            }
    }
}
#endif
