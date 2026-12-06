import SwiftUI
import BlackTeamKit
import Speech
import AVFoundation

/// Native macOS live voice dictation for the `/blackteam` composer bar.
/// Prefers on-device Apple Speech recognition when available so dictation stays private and local.
/// Hands microphone audio to whichever recognition request is current, so a request can be replaced mid-recording.
private final class AudioFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    func use(_ next: SFSpeechAudioBufferRecognitionRequest?) { lock.lock(); request = next; lock.unlock() }
    func append(_ buffer: AVAudioPCMBuffer) { lock.lock(); let current = request; lock.unlock(); current?.append(buffer) }
}

@MainActor
final class MacVoiceDictation: ObservableObject {
    @Published private(set) var isRecording = false
    @Published var errorMessage: String?

    private var audioEngine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let feed = AudioFeed()
    private var transcript = DictationTranscript()
    private var onUpdate: ((String) -> Void)?
    /// Counts recognition passes, so a late callback from a pass that was replaced is ignored.
    private var pass = 0
    private var recentRestarts: [Date] = []

    func toggle(existingText: String, onUpdate: @escaping (String) -> Void) {
        if isRecording {
            stop()
            return
        }
        errorMessage = nil
        transcript = DictationTranscript(existing: existingText)
        self.onUpdate = onUpdate
        Task { await startWithPermissions() }
    }

    /// Only the person ends a dictation: a pause in speech does not.
    func stop() {
        pass += 1
        feed.use(nil)
        if let engine = audioEngine {
            if engine.isRunning { engine.stop() }
            engine.inputNode.removeTap(onBus: 0)
        }
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        audioEngine = nil
        recognitionRequest = nil
        recognitionTask = nil
        recognizer = nil
        isRecording = false
    }

    private func startWithPermissions() async {
        let speechStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        guard speechStatus == .authorized else {
            errorMessage = "Allow Speech Recognition in System Settings to dictate."
            return
        }

        let micAllowed: Bool
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            micAllowed = true
        case .notDetermined:
            micAllowed = await AVCaptureDevice.requestAccess(for: .audio)
        default:
            micAllowed = false
        }
        guard micAllowed else {
            errorMessage = "Allow Microphone access in System Settings to dictate."
            return
        }

        beginRecording()
    }

    private func beginRecording() {
        stop()

        guard let recognizer = SFSpeechRecognizer(locale: .current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable else {
            errorMessage = "Speech recognition is not available right now."
            return
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            errorMessage = "No active microphone input found."
            return
        }

        let feed = self.feed
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            feed.append(buffer)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            errorMessage = "Could not start microphone: \(error.localizedDescription)"
            return
        }

        audioEngine = engine
        self.recognizer = recognizer
        isRecording = true
        recentRestarts = []
        listen()
    }

    /// Starts one recognition pass on the running microphone. The recognizer ends a pass after a pause in speech;
    /// the next pass then carries on behind the text already heard, until the person presses the button again.
    private func listen() {
        guard isRecording, let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        pass += 1
        let mine = pass
        recognitionRequest = request
        feed.use(request)
        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let spoken = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failure = error as NSError?
            Task { @MainActor [weak self] in
                guard let self, self.isRecording, self.pass == mine else { return }
                if let spoken, !spoken.isEmpty {
                    self.transcript.heard(spoken)
                    self.onUpdate?(self.transcript.text)
                }
                guard isFinal || failure != nil else { return }
                // The pass is over. Keep what was heard and listen again.
                self.transcript.endStretch()
                self.recognitionTask = nil
                let now = Date()
                self.recentRestarts = self.recentRestarts.filter { now.timeIntervalSince($0) < 5 } + [now]
                if self.recentRestarts.count > 4 {
                    // The recognizer is failing straight away, not pausing: say why and stop.
                    self.errorMessage = failure?.localizedDescription ?? "Speech recognition stopped."
                    self.stop()
                    return
                }
                self.listen()
            }
        }
    }
}

/// Compact native mic toggle sitting right beside Send in the composer bar.
struct VoiceDictationButton: View {
    @ObservedObject var dictation: MacVoiceDictation
    let currentText: String
    let enabled: Bool
    let onUpdate: (String) -> Void
    @Environment(\.btTheme) private var theme
    @State private var hover = false

    var body: some View {
        Button {
            dictation.toggle(existingText: currentText, onUpdate: onUpdate)
        } label: {
            ZStack {
                Circle()
                    .fill(dictation.isRecording ? theme.accent.opacity(theme.isDark ? 0.24 : 0.16) : (hover ? theme.surface2 : theme.field))
                Circle()
                    .inset(by: 0.5)
                    .stroke(dictation.isRecording ? theme.accent : theme.line, lineWidth: 1)
                if dictation.isRecording {
                    Image(systemName: "waveform")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.accent)
                } else {
                    Image(systemName: "mic")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(enabled ? theme.ink2 : theme.faint)
                }
            }
            .frame(width: 32, height: 32)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled && !dictation.isRecording)
        .onHover { hover = $0 }
        .help(dictation.isRecording ? "Stop voice dictation" : "Dictate with your microphone")
        .accessibilityLabel(dictation.isRecording ? "Stop voice dictation" : "Voice dictation")
    }
}
