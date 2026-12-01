import AppKit
import AVFoundation
import Foundation
import Observation
import os
import Speech
import SwiftUI

// MARK: - Dictation Target & Error Types

enum DictationTarget: Equatable, Sendable {
    case chatComposer
    case notesEditor
}

enum DictationPermissionPane: Equatable, Sendable {
    case microphone
    case speechRecognition

    var title: String {
        switch self {
        case .microphone: return "Microphone"
        case .speechRecognition: return "Speech Recognition"
        }
    }

    var settingsURL: URL? {
        switch self {
        case .microphone:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        case .speechRecognition:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition")
        }
    }
}

enum DictationError: LocalizedError, Sendable {
    case microphoneDenied
    case speechRecognitionDenied
    case speechRecognitionRestricted
    case recognizerUnavailable
    case invalidAudioInputFormat
    case audioEngineFailed(String)

    var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            return "Microphone access is denied. Enable Open Learning Notes in System Settings → Privacy & Security → Microphone."
        case .speechRecognitionDenied:
            return "Speech Recognition access is denied. Enable Open Learning Notes in System Settings → Privacy & Security → Speech Recognition."
        case .speechRecognitionRestricted:
            return "Speech Recognition is restricted on this Mac by system policy."
        case .recognizerUnavailable:
            return "Apple Speech Recognition is currently unavailable for your system locale."
        case .invalidAudioInputFormat:
            return "No active audio input device was detected. Connect or select a microphone in System Settings."
        case .audioEngineFailed(let detail):
            return "Could not start microphone capture: \(detail)"
        }
    }

    var permissionPane: DictationPermissionPane? {
        switch self {
        case .microphoneDenied:
            return .microphone
        case .speechRecognitionDenied:
            return .speechRecognition
        default:
            return nil
        }
    }
}

// MARK: - Real-Time Audio Thread Sink (Nonisolated, Swift 6 Sendable)

/// Receives `AVAudioPCMBuffer` callbacks directly on CoreAudio's real-time render thread,
/// forwards audio to `SFSpeechAudioBufferRecognitionRequest` (thread-safe per Apple docs),
/// and throttles normalized RMS level updates (~20 Hz) before hopping to `@MainActor`.
private final class DictationAudioBufferSink: @unchecked Sendable {
    private let request: SFSpeechAudioBufferRecognitionRequest
    private let onLevel: @Sendable (Float) -> Void
    private let lastDispatchLock = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    private let minIntervalNanoseconds: UInt64 = 50_000_000 // ~20 Hz UI updates

    init(
        request: SFSpeechAudioBufferRecognitionRequest,
        onLevel: @escaping @Sendable (Float) -> Void
    ) {
        self.request = request
        self.onLevel = onLevel
    }

    func process(_ buffer: AVAudioPCMBuffer) {
        request.append(buffer)

        let now = DispatchTime.now().uptimeNanoseconds
        let shouldDispatch: Bool = lastDispatchLock.withLockIfAvailable { lastSent in
            if now >= lastSent && (now - lastSent) >= minIntervalNanoseconds {
                lastSent = now
                return true
            }
            return false
        } ?? false

        guard shouldDispatch else { return }
        let level = Self.computeNormalizedRMS(from: buffer)
        onLevel(level)
    }

    private static func computeNormalizedRMS(from buffer: AVAudioPCMBuffer) -> Float {
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0, let channelData = buffer.floatChannelData?[0] else {
            return 0.0
        }

        // Stride by 2 for lightweight realtime calculation on 1024-sample buffers.
        let step = frameLength > 256 ? 2 : 1
        var sumSquares: Float = 0.0
        var sampleCount: Int = 0
        var index = 0
        while index < frameLength {
            let sample = channelData[index]
            sumSquares += sample * sample
            sampleCount += 1
            index += step
        }

        guard sampleCount > 0 else { return 0.0 }
        let rms = sqrtf(sumSquares / Float(sampleCount))
        // Convert linear RMS into perceptual decibels (-54 dB floor .. -10 dB peak).
        let db = 20.0 * log10f(max(rms, 1e-6))
        let normalized = (db + 54.0) / 44.0
        return min(max(normalized, 0.0), 1.0)
    }
}

private struct RecognitionCallbackSnapshot: Sendable {
    let transcript: String?
    let isFinal: Bool
    let errorDomain: String?
    let errorCode: Int?
    let errorDescription: String?
}

// MARK: - Native macOS Speech Dictation Controller

@MainActor
@Observable
final class SpeechDictationController {
    private(set) var isListening: Bool = false
    private(set) var isStarting: Bool = false
    private(set) var activeTarget: DictationTarget?
    private(set) var audioLevel: Float = 0.0
    private(set) var isUsingOnDeviceRecognition: Bool = false
    private(set) var liveTranscript: String = ""
    private(set) var lastErrorMessage: String?
    private(set) var deniedPermissionPane: DictationPermissionPane?

    /// Optional status/error notifier wired by `AppState` to surface concise toasts.
    var onStatusMessage: ((String, ToastBanner.Style) -> Void)?

    private var sessionToken: UInt64 = 0
    private var audioEngine: AVAudioEngine?
    private var hasInstalledTap: Bool = false
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var startTask: Task<Void, Never>?
    private var silenceTask: Task<Void, Never>?

    private var prefixText: String = ""
    private var onTextUpdate: (@MainActor (String) -> Void)?

    private let initialSilenceTimeoutSeconds: Double = 14.0
    private let postSpeechSilenceTimeoutSeconds: Double = 6.0

    func isActive(for target: DictationTarget) -> Bool {
        (isListening || isStarting) && activeTarget == target
    }

    func dismissPermissionNotice() {
        deniedPermissionPane = nil
        lastErrorMessage = nil
    }

    func toggle(
        target: DictationTarget,
        initialText: String,
        onUpdate: @escaping @MainActor (String) -> Void
    ) {
        if isActive(for: target) {
            stop()
            return
        }

        stop()
        lastErrorMessage = nil
        deniedPermissionPane = nil
        activeTarget = target
        isStarting = true
        let token = sessionToken

        startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.beginSession(
                token: token,
                target: target,
                initialText: initialText,
                onUpdate: onUpdate
            )
        }
    }

    func stop() {
        sessionToken &+= 1
        startTask?.cancel()
        startTask = nil
        silenceTask?.cancel()
        silenceTask = nil

        if let engine = audioEngine {
            if hasInstalledTap {
                engine.inputNode.removeTap(onBus: 0)
                hasInstalledTap = false
            }
            if engine.isRunning {
                engine.stop()
            }
            engine.reset()
        }
        audioEngine = nil

        recognitionRequest?.endAudio()
        recognitionRequest = nil

        recognitionTask?.cancel()
        recognitionTask = nil

        onTextUpdate = nil
        prefixText = ""
        isStarting = false
        isListening = false
        activeTarget = nil
        audioLevel = 0.0
        liveTranscript = ""
    }

    func openPrivacySettings(for pane: DictationPermissionPane? = nil) {
        let resolvedPane = pane ?? deniedPermissionPane ?? .microphone
        guard let url = resolvedPane.settingsURL else { return }
        NSWorkspace.shared.open(url)
    }

    /// Combines an existing draft prefix and a live partial/final transcript with natural spacing.
    static func composeText(prefix: String, transcript: String) -> String {
        let trimmedTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTranscript.isEmpty else { return prefix }
        guard !prefix.isEmpty else { return trimmedTranscript }
        let needsSpace: Bool
        if let last = prefix.last {
            needsSpace = !last.isWhitespace && !last.isNewline
        } else {
            needsSpace = false
        }
        return needsSpace ? "\(prefix) \(trimmedTranscript)" : "\(prefix)\(trimmedTranscript)"
    }

    // MARK: - Private Session Lifecycle

    private func beginSession(
        token: UInt64,
        target: DictationTarget,
        initialText: String,
        onUpdate: @escaping @MainActor (String) -> Void
    ) async {
        do {
            try await ensurePermissions()
            guard sessionToken == token, !Task.isCancelled else { return }

            guard let recognizer = SFSpeechRecognizer(locale: Locale.current)
                ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
                  recognizer.isAvailable else {
                throw DictationError.recognizerUnavailable
            }

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.addsPunctuation = true
            if recognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = true
                isUsingOnDeviceRecognition = true
            } else {
                request.requiresOnDeviceRecognition = false
                isUsingOnDeviceRecognition = false
            }

            let engine = AVAudioEngine()
            let inputNode = engine.inputNode
            let recordingFormat = inputNode.outputFormat(forBus: 0)
            guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
                throw DictationError.invalidAudioInputFormat
            }

            self.audioEngine = engine
            self.recognitionRequest = request
            self.prefixText = initialText
            self.onTextUpdate = onUpdate
            self.liveTranscript = ""

            let sink = DictationAudioBufferSink(request: request) { [weak self] level in
                Task { @MainActor [weak self] in
                    self?.applyAudioLevel(level, for: token)
                }
            }

            Self.installAudioTap(on: inputNode, format: recordingFormat, sink: sink)
            self.hasInstalledTap = true

            engine.prepare()
            do {
                try engine.start()
            } catch {
                throw DictationError.audioEngineFailed(error.localizedDescription)
            }

            self.recognitionTask = Self.startRecognitionTask(
                recognizer: recognizer,
                request: request
            ) { [weak self] snapshot in
                Task { @MainActor [weak self] in
                    self?.handleRecognitionSnapshot(snapshot, for: token)
                }
            }

            self.isStarting = false
            self.isListening = true
            self.activeTarget = target
            self.scheduleSilenceTimeout(seconds: initialSilenceTimeoutSeconds, for: token)
        } catch let dictationError as DictationError {
            guard sessionToken == token else { return }
            stop()
            let message = dictationError.localizedDescription
            lastErrorMessage = message
            deniedPermissionPane = dictationError.permissionPane
            onStatusMessage?(message, dictationError.permissionPane != nil ? .warning : .error)
        } catch {
            guard sessionToken == token else { return }
            stop()
            let message = "Voice dictation failed: \(error.localizedDescription)"
            lastErrorMessage = message
            onStatusMessage?(message, .error)
        }
    }

    private func ensurePermissions() async throws {
        // 1. Microphone permission
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            break
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            guard granted else { throw DictationError.microphoneDenied }
        case .denied, .restricted:
            throw DictationError.microphoneDenied
        @unknown default:
            throw DictationError.microphoneDenied
        }

        // 2. Speech Recognition permission
        let speechStatus: SFSpeechRecognizerAuthorizationStatus
        let currentStatus = SFSpeechRecognizer.authorizationStatus()
        if currentStatus == .notDetermined {
            speechStatus = await Self.requestSpeechAuthorization()
        } else {
            speechStatus = currentStatus
        }

        switch speechStatus {
        case .authorized:
            return
        case .denied:
            throw DictationError.speechRecognitionDenied
        case .restricted:
            throw DictationError.speechRecognitionRestricted
        case .notDetermined:
            throw DictationError.speechRecognitionDenied
        @unknown default:
            throw DictationError.speechRecognitionDenied
        }
    }

    private func applyAudioLevel(_ rawLevel: Float, for token: UInt64) {
        guard sessionToken == token, isListening else { return }
        // Exponential smoothing (fast attack, smooth release) for crisp non-jittery bars.
        let alpha: Float = rawLevel > audioLevel ? 0.45 : 0.22
        audioLevel = (audioLevel * (1.0 - alpha)) + (rawLevel * alpha)
    }

    private func handleRecognitionSnapshot(_ snapshot: RecognitionCallbackSnapshot, for token: UInt64) {
        guard sessionToken == token else { return }

        if let transcript = snapshot.transcript {
            let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                liveTranscript = trimmed
                let composed = Self.composeText(prefix: prefixText, transcript: trimmed)
                onTextUpdate?(composed)
                scheduleSilenceTimeout(seconds: postSpeechSilenceTimeoutSeconds, for: token)
            }
        }

        if snapshot.isFinal {
            stop()
            return
        }

        if let errorDescription = snapshot.errorDescription {
            let isBenignNoSpeech = (snapshot.errorCode == 1110) // kAFAssistantErrorDomain "No speech detected"
            let isCancellation = (snapshot.errorCode == 203 || snapshot.errorCode == 216 || snapshot.errorCode == 301)
            let hadTranscript = !liveTranscript.isEmpty
            stop()

            if isCancellation || (isBenignNoSpeech && hadTranscript) {
                return
            }
            if isBenignNoSpeech {
                onStatusMessage?("No speech detected.", .info)
                return
            }
            lastErrorMessage = errorDescription
            onStatusMessage?("Dictation stopped: \(errorDescription)", .warning)
        }
    }

    private func scheduleSilenceTimeout(seconds: Double, for token: UInt64) {
        silenceTask?.cancel()
        silenceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.sessionToken == token, self.isListening else { return }
            self.stop()
        }
    }

    // MARK: - Nonisolated Framework Bridges (Zero MainActor Isolation on Background/Audio Threads)

    private nonisolated static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    private nonisolated static func installAudioTap(
        on inputNode: AVAudioInputNode,
        format: AVAudioFormat,
        sink: DictationAudioBufferSink
    ) {
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            sink.process(buffer)
        }
    }

    private nonisolated static func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        onEvent: @escaping @Sendable (RecognitionCallbackSnapshot) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            let nsError = error as NSError?
            let snapshot = RecognitionCallbackSnapshot(
                transcript: result?.bestTranscription.formattedString,
                isFinal: result?.isFinal ?? false,
                errorDomain: nsError?.domain,
                errorCode: nsError?.code,
                errorDescription: error?.localizedDescription
            )
            onEvent(snapshot)
        }
    }
}

// MARK: - Subtle Animated 3-Bar Live Audio Waveform & Permission Action Strip

/// Crisp 3-bar audio level indicator driven by smoothed live microphone amplitude (`0...1`).
struct DictationWaveformBars: View {
    let level: Float
    let tint: Color
    var maxHeight: CGFloat = 12
    var barWidth: CGFloat = 2.2

    private let multipliers: [CGFloat] = [0.68, 1.0, 0.58]

    var body: some View {
        let clamped = CGFloat(min(max(level, 0.0), 1.0))
        // Maintain a gentle baseline so the waveform stays visibly alive during quiet pauses.
        let floorLevel: CGFloat = 0.24

        HStack(spacing: 2) {
            ForEach(0..<3, id: \.self) { index in
                let scaled = min(1.0, floorLevel + clamped * 0.85) * multipliers[index]
                let barHeight = max(3.5, maxHeight * scaled)

                Capsule(style: .continuous)
                    .fill(tint)
                    .frame(width: barWidth, height: barHeight)
            }
        }
        .frame(height: maxHeight)
        .animation(.easeOut(duration: 0.09), value: level)
    }
}

/// Pulsing coral stop badge used inside active dictation pills.
struct DictationPulsingStopDot: View {
    var size: CGFloat = 18
    @State private var isPulsing = false

    var body: some View {
        ZStack {
            Circle()
                .fill(OLNTheme.fragileCoral.opacity(isPulsing ? 0.14 : 0.34))
                .frame(width: size + 5, height: size + 5)
                .scaleEffect(isPulsing ? 1.18 : 0.92)

            Circle()
                .fill(OLNTheme.fragileCoral)
                .frame(width: size, height: size)

            Image(systemName: "stop.fill")
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(Color.white)
        }
        .frame(width: size + 5, height: size + 5)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                isPulsing = true
            }
        }
    }
}

/// Compact dismissible inline hint shown only when Microphone or Speech permission was denied.
struct DictationPermissionHintBar: View {
    let pane: DictationPermissionPane
    let theme: ThemePalette
    let onOpenSettings: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "mic.slash")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.amberInk)

            Text("\(pane.title) access is required for voice dictation.")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(theme.inkSecondary)
                .lineLimit(1)

            Spacer(minLength: 6)

            Button("Open Privacy Settings") {
                onOpenSettings()
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(theme.inkTertiary)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(theme.amberBg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(theme.amberInk.opacity(0.22), lineWidth: 0.75)
        )
    }
}
