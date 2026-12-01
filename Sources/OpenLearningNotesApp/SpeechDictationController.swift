import AppKit
import AVFoundation
import CoreEngine
import Foundation
import Observation
import os
import SwiftUI

// MARK: - Dictation Target, Phase & Permission Types

enum DictationTarget: Equatable, Sendable {
    case chatComposer
    case notesEditor
}

enum DictationPhase: Equatable, Sendable {
    case idle
    case recording
    case transcribing
    case polishing
}

enum DictationPermissionKind: Equatable, Sendable {
    case microphone

    var title: String {
        switch self {
        case .microphone: return "Microphone"
        }
    }

    var settingsURL: URL? {
        switch self {
        case .microphone:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        }
    }
}

enum DictationError: LocalizedError, Sendable {
    case microphoneDenied
    case invalidAudioInputFormat
    case converterCreationFailed
    case audioFileCreationFailed(String)
    case audioEngineFailed(String)
    case recordingEmpty

    var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            return "Microphone access is denied. Enable Open Learning Notes in System Settings → Privacy & Security → Microphone."
        case .invalidAudioInputFormat:
            return "No active audio input device was detected. Connect or select a microphone in System Settings."
        case .converterCreationFailed:
            return "Could not configure 16 kHz mono audio converter for the current microphone."
        case .audioFileCreationFailed(let detail):
            return "Could not create temporary recording file: \(detail)"
        case .audioEngineFailed(let detail):
            return "Could not start microphone capture: \(detail)"
        case .recordingEmpty:
            return "No audio was captured. Speak closer to the microphone and try again."
        }
    }

    var permissionKind: DictationPermissionKind? {
        switch self {
        case .microphoneDenied:
            return .microphone
        default:
            return nil
        }
    }
}

// MARK: - Real-Time Audio Thread WAV Recorder & RMS Sink (Nonisolated, Swift 6 Sendable)

/// Captures live `AVAudioPCMBuffer` callbacks on CoreAudio's real-time render thread,
/// resamples/downmixes into 16 kHz mono 16-bit signed linear PCM `.wav`, and throttles
/// smoothed RMS amplitude updates (~20 Hz) with zero `@MainActor` access on the audio thread.
private final class VoiceWAVRecorderSink: @unchecked Sendable {
    private struct RecorderState {
        var audioFile: AVAudioFile?
        let converter: AVAudioConverter
        let inputFormat: AVAudioFormat
        let targetFormat: AVAudioFormat
        var isClosed: Bool = false
        var writtenFrames: Int64 = 0
        var lastWriteError: String?
    }

    private let stateLock: OSAllocatedUnfairLock<RecorderState>
    private let lastDispatchLock = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    private let onLevel: @Sendable (Float) -> Void
    private let minIntervalNanoseconds: UInt64 = 50_000_000 // ~20 Hz UI updates

    static let targetSampleRate: Double = 16_000.0

    init(
        wavURL: URL,
        inputFormat: AVAudioFormat,
        onLevel: @escaping @Sendable (Float) -> Void
    ) throws {
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: true
        ) else {
            throw DictationError.converterCreationFailed
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw DictationError.converterCreationFailed
        }

        let wavSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Self.targetSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]

        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(
                forWriting: wavURL,
                settings: wavSettings,
                commonFormat: .pcmFormatInt16,
                interleaved: true
            )
        } catch {
            throw DictationError.audioFileCreationFailed(error.localizedDescription)
        }

        self.onLevel = onLevel
        self.stateLock = OSAllocatedUnfairLock(
            uncheckedState: RecorderState(
                audioFile: audioFile,
                converter: converter,
                inputFormat: inputFormat,
                targetFormat: targetFormat
            )
        )
    }

    func process(_ inputBuffer: AVAudioPCMBuffer) {
        guard inputBuffer.frameLength > 0 else { return }

        stateLock.withLockUnchecked { state in
            guard !state.isClosed, let file = state.audioFile else { return }

            let ratio = state.targetFormat.sampleRate / max(state.inputFormat.sampleRate, 1.0)
            let estimatedFrames = Int(ceil(Double(inputBuffer.frameLength) * ratio)) + 64
            let outputCapacity = AVAudioFrameCount(max(estimatedFrames, 512))

            guard let outputBuffer = AVAudioPCMBuffer(
                pcmFormat: state.targetFormat,
                frameCapacity: outputCapacity
            ) else {
                return
            }

            var didProvideInput = false
            var conversionError: NSError?
            let status = state.converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
                if didProvideInput {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                didProvideInput = true
                outStatus.pointee = .haveData
                return inputBuffer
            }

            if let conversionError {
                state.lastWriteError = conversionError.localizedDescription
                return
            }

            guard status != .error, outputBuffer.frameLength > 0 else { return }

            do {
                try file.write(from: outputBuffer)
                state.writtenFrames += Int64(outputBuffer.frameLength)
            } catch {
                state.lastWriteError = error.localizedDescription
            }
        }

        let now = DispatchTime.now().uptimeNanoseconds
        let shouldDispatch: Bool = lastDispatchLock.withLockIfAvailable { lastSent in
            if now >= lastSent && (now - lastSent) >= minIntervalNanoseconds {
                lastSent = now
                return true
            }
            return false
        } ?? false

        guard shouldDispatch else { return }
        let level = Self.computeNormalizedRMS(from: inputBuffer)
        onLevel(level)
    }

    /// Flushes and closes the underlying `AVAudioFile` synchronously so the WAV header is finalized
    /// before Whisper / Direct API reads the file.
    @discardableResult
    func finish() -> (writtenFrames: Int64, writeError: String?) {
        stateLock.withLockUnchecked { state in
            state.isClosed = true
            state.audioFile = nil
            return (state.writtenFrames, state.lastWriteError)
        }
    }

    private static func computeNormalizedRMS(from buffer: AVAudioPCMBuffer) -> Float {
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0.0 }

        let step = frameLength > 256 ? 2 : 1
        var sumSquares: Float = 0.0
        var sampleCount: Int = 0

        if let channelData = buffer.floatChannelData?[0] {
            var index = 0
            while index < frameLength {
                let sample = channelData[index]
                sumSquares += sample * sample
                sampleCount += 1
                index += step
            }
        } else if let int16Data = buffer.int16ChannelData?[0] {
            let scale: Float = 1.0 / Float(Int16.max)
            var index = 0
            while index < frameLength {
                let sample = Float(int16Data[index]) * scale
                sumSquares += sample * sample
                sampleCount += 1
                index += step
            }
        } else {
            return 0.0
        }

        guard sampleCount > 0 else { return 0.0 }
        let rms = sqrtf(sumSquares / Float(sampleCount))
        // Convert linear RMS into perceptual decibels (-54 dB floor .. -10 dB peak).
        let db = 20.0 * log10f(max(rms, 1e-6))
        let normalized = (db + 54.0) / 44.0
        return min(max(normalized, 0.0), 1.0)
    }
}

// MARK: - Siri-Free macOS Voice Dictation Controller (AVAudioEngine -> 16 kHz Mono WAV -> CoreEngine)

@MainActor
@Observable
final class SpeechDictationController {
    private(set) var phase: DictationPhase = .idle
    private(set) var activeTarget: DictationTarget?
    private(set) var audioLevel: Float = 0.0
    private(set) var statusHint: String?
    private(set) var errorMessage: String?
    private(set) var permissionDeniedKind: DictationPermissionKind?

    var isListening: Bool { phase == .recording }
    var isProcessing: Bool { phase == .transcribing || phase == .polishing }

    /// Optional status/error notifier wired by `AppState` to surface concise toasts.
    var onStatusMessage: ((String, ToastBanner.Style) -> Void)?

    private struct ActiveSessionHandlers {
        let target: DictationTarget
        let prefixText: String
        let willPolishWithAgent: Bool
        let transcribeAndRefine: @Sendable (URL) async throws -> VoiceRefinementResult
        let onComplete: @MainActor (VoiceRefinementResult, String) -> Void
    }

    private var sessionToken: UInt64 = 0
    private var audioEngine: AVAudioEngine?
    private var hasInstalledTap: Bool = false
    private var recorderSink: VoiceWAVRecorderSink?
    private var currentWAVURL: URL?
    private var activeHandlers: ActiveSessionHandlers?

    private var startTask: Task<Void, Never>?
    private var maxDurationTask: Task<Void, Never>?
    private var processingTask: Task<Void, Never>?

    private let maxRecordingSeconds: Double = 180.0

    func isActive(for target: DictationTarget) -> Bool {
        phase != .idle && activeTarget == target
    }

    func phase(for target: DictationTarget) -> DictationPhase {
        activeTarget == target ? phase : .idle
    }

    func dismissPermissionNotice() {
        permissionDeniedKind = nil
        errorMessage = nil
    }

    /// Toggles voice dictation for `target`:
    /// - When `.idle`: requests Microphone permission only (never Siri / SFSpeechRecognizer) and begins 16 kHz WAV capture.
    /// - When `.recording` for the same `target`: stops capture, flushes WAV, transcribes + refines, deletes temp WAV, and calls `onComplete`.
    /// - When `.recording` for another target: cancels the other target and starts recording for `target`.
    /// - When `.transcribing` or `.polishing`: ignored (use `cancel()` to abort processing).
    func toggle(
        target: DictationTarget,
        initialText: String,
        willPolishWithAgent: Bool,
        transcribeAndRefine: @escaping @Sendable (URL) async throws -> VoiceRefinementResult,
        onComplete: @escaping @MainActor (VoiceRefinementResult, String) -> Void
    ) {
        if phase == .recording && activeTarget == target {
            finishRecording()
            return
        }

        if isProcessing {
            return
        }

        if phase != .idle {
            cancel()
        }

        errorMessage = nil
        permissionDeniedKind = nil
        activeTarget = target
        statusHint = "Starting microphone…"
        let handlers = ActiveSessionHandlers(
            target: target,
            prefixText: initialText,
            willPolishWithAgent: willPolishWithAgent,
            transcribeAndRefine: transcribeAndRefine,
            onComplete: onComplete
        )
        activeHandlers = handlers
        sessionToken &+= 1
        let token = sessionToken

        startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.beginRecordingSession(token: token, handlers: handlers)
        }
    }

    /// Finishes an active recording and runs the async transcription + coding-agent polish pipeline.
    func finishRecording() {
        guard phase == .recording, let handlers = activeHandlers else { return }

        maxDurationTask?.cancel()
        maxDurationTask = nil

        let wavURL = currentWAVURL
        currentWAVURL = nil

        let recordingSummary = teardownAudioEngineAndFlushFile()
        audioLevel = 0.0

        guard let wavURL else {
            resetToIdle()
            return
        }

        if recordingSummary.writtenFrames <= 0 {
            Self.deleteTemporaryAudioFile(at: wavURL)
            resetToIdle()
            if let writeErr = recordingSummary.writeError, !writeErr.isEmpty {
                let message = "Audio recording failed: \(writeErr)"
                errorMessage = message
                onStatusMessage?(message, .error)
            } else {
                onStatusMessage?("No speech detected.", .info)
            }
            return
        }

        phase = .transcribing
        statusHint = "Transcribing…"
        let token = sessionToken

        processingTask = Task { @MainActor [weak self] in
            guard let self else {
                Self.deleteTemporaryAudioFile(at: wavURL)
                return
            }
            defer {
                Self.deleteTemporaryAudioFile(at: wavURL)
            }

            // Smoothly advance visual status from "Transcribing…" to "Polishing…" while
            // Stage 2 coding-agent refinement runs (local Whisper typically finishes in ~0.3s).
            var polishHintTask: Task<Void, Never>?
            if handlers.willPolishWithAgent {
                polishHintTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(450))
                    guard !Task.isCancelled,
                          let self,
                          self.sessionToken == token,
                          self.phase == .transcribing else { return }
                    self.phase = .polishing
                    self.statusHint = "Polishing…"
                }
            }
            defer { polishHintTask?.cancel() }

            do {
                let result = try await handlers.transcribeAndRefine(wavURL)
                guard self.sessionToken == token, !Task.isCancelled else { return }

                let composed = Self.composeText(
                    prefix: handlers.prefixText,
                    transcript: result.refinedText,
                    target: handlers.target
                )
                self.resetToIdle()
                handlers.onComplete(result, composed)
            } catch is CancellationError {
                guard self.sessionToken == token else { return }
                self.resetToIdle()
            } catch let voiceError as VoicePipelineError {
                guard self.sessionToken == token else { return }
                self.resetToIdle()
                if case .emptyTranscript = voiceError {
                    self.onStatusMessage?("No speech detected.", .info)
                    return
                }
                let message = voiceError.localizedDescription
                self.errorMessage = message
                self.onStatusMessage?(message, .warning)
            } catch {
                guard self.sessionToken == token else { return }
                self.resetToIdle()
                let message = "Voice transcription failed: \(error.localizedDescription)"
                self.errorMessage = message
                self.onStatusMessage?(message, .error)
            }
        }
    }

    /// Aborts any active recording or in-flight transcription and deletes the temp WAV immediately.
    func cancel() {
        sessionToken &+= 1
        startTask?.cancel()
        startTask = nil
        maxDurationTask?.cancel()
        maxDurationTask = nil
        processingTask?.cancel()
        processingTask = nil

        _ = teardownAudioEngineAndFlushFile()

        if let wavURL = currentWAVURL {
            Self.deleteTemporaryAudioFile(at: wavURL)
            currentWAVURL = nil
        }

        resetToIdle()
    }

    /// Convenience alias for aborting active dictation on view/tab switches, shutdown, or submit.
    func stop() {
        cancel()
    }

    func openPrivacySettings(for kind: DictationPermissionKind? = nil) {
        let resolvedKind = kind ?? permissionDeniedKind ?? .microphone
        guard let url = resolvedKind.settingsURL else { return }
        NSWorkspace.shared.open(url)
    }

    /// Combines an existing draft prefix and a transcribed/refined snippet with natural spacing or newlines.
    static func composeText(
        prefix: String,
        transcript: String,
        target: DictationTarget = .chatComposer
    ) -> String {
        let trimmedTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTranscript.isEmpty else { return prefix }
        guard !prefix.isEmpty else { return trimmedTranscript }

        guard let lastChar = prefix.last else { return trimmedTranscript }
        if lastChar.isWhitespace || lastChar.isNewline {
            return "\(prefix)\(trimmedTranscript)"
        }

        if target == .notesEditor {
            // If the note currently ends on a Markdown heading line without a trailing newline, start a new paragraph.
            let lastLine = prefix.components(separatedBy: .newlines).last ?? prefix
            if lastLine.trimmingCharacters(in: .whitespaces).hasPrefix("#") {
                return "\(prefix)\n\n\(trimmedTranscript)"
            }
        }

        return "\(prefix) \(trimmedTranscript)"
    }

    // MARK: - Private Recording Lifecycle

    private func beginRecordingSession(
        token: UInt64,
        handlers: ActiveSessionHandlers
    ) async {
        do {
            try await ensureMicrophonePermission()
            guard sessionToken == token, !Task.isCancelled else { return }

            let engine = AVAudioEngine()
            let inputNode = engine.inputNode
            let inputFormat = inputNode.outputFormat(forBus: 0)
            guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
                throw DictationError.invalidAudioInputFormat
            }

            let wavURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("oln-voice-\(UUID().uuidString).wav", isDirectory: false)

            let sink = try VoiceWAVRecorderSink(
                wavURL: wavURL,
                inputFormat: inputFormat
            ) { [weak self] level in
                Task { @MainActor [weak self] in
                    self?.applyAudioLevel(level, for: token)
                }
            }

            self.audioEngine = engine
            self.recorderSink = sink
            self.currentWAVURL = wavURL

            Self.installAudioTap(on: inputNode, format: inputFormat, sink: sink)
            self.hasInstalledTap = true

            engine.prepare()
            do {
                try engine.start()
            } catch {
                throw DictationError.audioEngineFailed(error.localizedDescription)
            }

            self.phase = .recording
            self.activeTarget = handlers.target
            self.statusHint = "Recording…"
            self.scheduleMaxDurationGuard(for: token)
        } catch let dictationError as DictationError {
            guard sessionToken == token else { return }
            cancel()
            let message = dictationError.localizedDescription
            errorMessage = message
            permissionDeniedKind = dictationError.permissionKind
            onStatusMessage?(message, dictationError.permissionKind != nil ? .warning : .error)
        } catch {
            guard sessionToken == token else { return }
            cancel()
            let message = "Voice dictation failed: \(error.localizedDescription)"
            errorMessage = message
            onStatusMessage?(message, .error)
        }
    }

    /// Requests ONLY Microphone permission (`AVCaptureDevice.requestAccess(for: .audio)`).
    /// Intentionally never touches `SFSpeechRecognizer` so macOS Siri & Dictation restrictions never apply.
    private func ensureMicrophonePermission() async throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            guard granted else { throw DictationError.microphoneDenied }
        case .denied, .restricted:
            throw DictationError.microphoneDenied
        @unknown default:
            throw DictationError.microphoneDenied
        }
    }

    private func applyAudioLevel(_ rawLevel: Float, for token: UInt64) {
        guard sessionToken == token, phase == .recording else { return }
        // Exponential smoothing (fast attack, smooth release) for crisp non-jittery bars.
        let alpha: Float = rawLevel > audioLevel ? 0.45 : 0.22
        audioLevel = (audioLevel * (1.0 - alpha)) + (rawLevel * alpha)
    }

    private func scheduleMaxDurationGuard(for token: UInt64) {
        maxDurationTask?.cancel()
        maxDurationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(self?.maxRecordingSeconds ?? 180.0))
            guard !Task.isCancelled,
                  let self,
                  self.sessionToken == token,
                  self.phase == .recording else { return }
            self.finishRecording()
        }
    }

    @discardableResult
    private func teardownAudioEngineAndFlushFile() -> (writtenFrames: Int64, writeError: String?) {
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

        let summary = recorderSink?.finish() ?? (writtenFrames: 0, writeError: nil)
        recorderSink = nil
        return summary
    }

    private func resetToIdle() {
        phase = .idle
        activeTarget = nil
        audioLevel = 0.0
        statusHint = nil
        activeHandlers = nil
        startTask = nil
        maxDurationTask = nil
        processingTask = nil
    }

    // MARK: - Nonisolated Audio & File Helpers

    private nonisolated static func installAudioTap(
        on inputNode: AVAudioInputNode,
        format: AVAudioFormat,
        sink: VoiceWAVRecorderSink
    ) {
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            sink.process(buffer)
        }
    }

    private nonisolated static func deleteTemporaryAudioFile(at url: URL) {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: url)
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

/// Compact dismissible inline hint shown only when Microphone permission was denied.
struct DictationPermissionHintBar: View {
    let kind: DictationPermissionKind
    let theme: ThemePalette
    let onOpenSettings: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "mic.slash")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.amberInk)

            Text("\(kind.title) access is required for voice dictation.")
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
