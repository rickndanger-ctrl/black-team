import SwiftUI
import Speech
import AVFoundation

/// Native macOS live voice dictation for the `/blackteam` composer bar.
/// Prefers on-device Apple Speech recognition when available so dictation stays private and local.
@MainActor
final class MacVoiceDictation: ObservableObject {
    @Published private(set) var isRecording = false
    @Published var errorMessage: String?

    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var prefixText: String = ""
    private var onUpdate: ((String) -> Void)?

    func toggle(existingText: String, onUpdate: @escaping (String) -> Void) {
        if isRecording {
            stop()
            return
        }
        errorMessage = nil
        self.prefixText = existingText.trimmingCharacters(in: .whitespacesAndNewlines)
        self.onUpdate = onUpdate
        Task { await startWithPermissions() }
    }

    func stop() {
        if let engine = audioEngine {
            if engine.isRunning { engine.stop() }
            engine.inputNode.removeTap(onBus: 0)
        }
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        audioEngine = nil
        recognitionRequest = nil
        recognitionTask = nil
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

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            errorMessage = "No active microphone input found."
            return
        }

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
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
        recognitionRequest = request
        isRecording = true

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                if let result {
                    let spoken = result.bestTranscription.formattedString
                    if !spoken.isEmpty {
                        let combined = self.prefixText.isEmpty ? spoken : "\(self.prefixText) \(spoken)"
                        self.onUpdate?(combined)
                    }
                    if result.isFinal { self.stop() }
                }
                if let error, self.isRecording {
                    let nsError = error as NSError
                    // Ignore benign cancellation codes triggered when the user stops dictation.
                    if nsError.code != 216 && nsError.code != 1110 {
                        self.errorMessage = error.localizedDescription
                    }
                    self.stop()
                }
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
