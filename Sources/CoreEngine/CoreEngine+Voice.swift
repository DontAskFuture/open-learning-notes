import CoreModels
import Foundation
import LLMBackends
import StorageEngine

// MARK: - Voice Pipeline Public Domain Types (Headless, Sendable, Codable)

/// Target destination where refined dictated text will be inserted.
public enum VoiceTranscriptTarget: String, Codable, Sendable, Hashable {
    case chatPrompt
    case noteBody
}

/// Transcription engine used for Stage 1 (Audio -> Raw Text).
public enum VoiceTranscriptionEngineKind: String, Codable, Sendable, Hashable {
    case localWhisperCLI
    case directAPIGemini
    case directAPIOpenAI
    case appleSpeech
    case unavailable
}

/// Live readiness snapshot of the Siri-free 2-stage voice pipeline.
public struct VoicePipelineStatus: Codable, Sendable, Hashable {
    public let preferredEngine: VoiceTranscriptionEngineKind
    public let whisperBinaryPath: String?
    public let whisperModelPath: String?
    public let isWhisperReady: Bool
    public let isDirectAPIAudioReady: Bool
    public let isAgentPolishReady: Bool
    public let statusSummary: String

    public init(
        preferredEngine: VoiceTranscriptionEngineKind,
        whisperBinaryPath: String?,
        whisperModelPath: String?,
        isWhisperReady: Bool,
        isDirectAPIAudioReady: Bool,
        isAgentPolishReady: Bool,
        statusSummary: String
    ) {
        self.preferredEngine = preferredEngine
        self.whisperBinaryPath = whisperBinaryPath
        self.whisperModelPath = whisperModelPath
        self.isWhisperReady = isWhisperReady
        self.isDirectAPIAudioReady = isDirectAPIAudioReady
        self.isAgentPolishReady = isAgentPolishReady
        self.statusSummary = statusSummary
    }
}

/// Combined output of Stage 1 (speech-to-text) and optional Stage 2 (Mode A coding-agent refinement).
public struct VoiceRefinementResult: Codable, Sendable, Hashable {
    public let rawTranscript: String
    public let refinedText: String
    public let engineUsed: VoiceTranscriptionEngineKind
    public let polishedByModel: String?
    public let transcribeMs: Int
    public let polishMs: Int

    public init(
        rawTranscript: String,
        refinedText: String,
        engineUsed: VoiceTranscriptionEngineKind,
        polishedByModel: String?,
        transcribeMs: Int,
        polishMs: Int
    ) {
        self.rawTranscript = rawTranscript
        self.refinedText = refinedText
        self.engineUsed = engineUsed
        self.polishedByModel = polishedByModel
        self.transcribeMs = transcribeMs
        self.polishMs = polishMs
    }
}

/// Typed, actionable errors emitted by the Siri-free voice pipeline.
public enum VoicePipelineError: Error, LocalizedError, Sendable {
    case audioFileNotFound(path: String)
    case noTranscriptionEngineAvailable(guidance: String)
    case whisperExecutionFailed(exitCode: Int32?, message: String)
    case whisperTimeout(timeoutSeconds: Double)
    case emptyTranscript
    case directAPITranscriptionFailed(provider: DirectAPIProvider, statusCode: Int?, message: String)
    case modelDownloadFailed(url: String, message: String)

    public var errorDescription: String? {
        switch self {
        case .audioFileNotFound(let path):
            return "Recorded audio file not found at \(path)."
        case .noTranscriptionEngineAvailable(let guidance):
            return guidance
        case .whisperExecutionFailed(let exitCode, let message):
            let code = exitCode.map { " (exit \($0))" } ?? ""
            let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty
                ? "Local whisper-cli failed\(code)."
                : "Local whisper-cli failed\(code): \(detail)"
        case .whisperTimeout(let timeoutSeconds):
            return "Local whisper-cli timed out after \(Int(timeoutSeconds.rounded()))s."
        case .emptyTranscript:
            return "No speech was detected in the recording."
        case .directAPITranscriptionFailed(let provider, let statusCode, let message):
            let code = statusCode.map { " (HTTP \($0))" } ?? ""
            return "\(provider.rawValue.capitalized) audio transcription failed\(code): \(message)"
        case .modelDownloadFailed(let url, let message):
            return "Failed to download Whisper model from \(url): \(message)"
        }
    }
}

// MARK: - Shared Cached CLI Runner for Voice Binary Discovery

actor VoiceCLIRunnerRegistry {
    static let shared = VoiceCLIRunnerRegistry()

    let runner = CLIProcessRunner()

    func resolveExecutable(named name: String, extraCandidatePaths: [String] = []) async -> String? {
        let searchPaths = await runner.resolvedSearchPaths()
        var candidates: [String] = []
        candidates.reserveCapacity(searchPaths.count + extraCandidatePaths.count)
        for dir in searchPaths {
            candidates.append((dir as NSString).appendingPathComponent(name))
        }
        candidates.append(contentsOf: extraCandidatePaths)

        var seen = Set<String>()
        for path in candidates {
            guard !seen.contains(path) else { continue }
            seen.insert(path)
            if FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }
}

// MARK: - OpenLearningCoreEngine 2-Stage Siri-Free Voice Pipeline

extension OpenLearningCoreEngine {
    /// Default on-disk directory storing GGML Whisper models (`~/Library/Application Support/open-learning-notes/models`).
    public static var defaultWhisperModelsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/open-learning-notes/models", isDirectory: true)
    }

    private static let preferredWhisperModelFilenames: [String] = [
        "ggml-base.en.bin",
        "ggml-base.bin",
        "ggml-small.en.bin",
        "ggml-tiny.en.bin"
    ]

    private static let whisperTimeoutSeconds: TimeInterval = 30.0
    private static let agentRefinementTimeoutSeconds: TimeInterval = 20.0
    private static let minimumValidModelBytes: Int64 = 1_000_000

    // MARK: - 1. Pipeline Readiness Status

    /// Inspects local `whisper-cli`, downloaded GGML models, BYOK Direct API audio keys,
    /// and active coding-agent polish availability without invoking slow network or subprocess probes.
    public func voicePipelineStatus() async -> VoicePipelineStatus {
        let whisperBinary = await Self.resolveWhisperBinaryPath()
        let whisperModel = Self.resolveWhisperModelPath(in: Self.defaultWhisperModelsDirectory)
        let isWhisperReady = (whisperBinary != nil && whisperModel != nil)

        let hasGeminiKey = await hasConfiguredDirectAPIKey(for: .gemini)
        let hasOpenAIKey = await hasConfiguredDirectAPIKey(for: .openAI)
        let isDirectAPIAudioReady = hasGeminiKey || hasOpenAIKey

        let isAgentPolishReady = await checkAgentPolishReadiness()

        let preferredEngine: VoiceTranscriptionEngineKind
        if isWhisperReady {
            preferredEngine = .localWhisperCLI
        } else if hasGeminiKey {
            preferredEngine = .directAPIGemini
        } else if hasOpenAIKey {
            preferredEngine = .directAPIOpenAI
        } else {
            preferredEngine = .unavailable
        }

        let summary = Self.makeVoiceStatusSummary(
            preferredEngine: preferredEngine,
            whisperBinaryPath: whisperBinary,
            whisperModelPath: whisperModel,
            isAgentPolishReady: isAgentPolishReady
        )

        return VoicePipelineStatus(
            preferredEngine: preferredEngine,
            whisperBinaryPath: whisperBinary,
            whisperModelPath: whisperModel,
            isWhisperReady: isWhisperReady,
            isDirectAPIAudioReady: isDirectAPIAudioReady,
            isAgentPolishReady: isAgentPolishReady,
            statusSummary: summary
        )
    }

    // MARK: - 2. Atomic GGML Whisper Model Downloader

    /// Downloads `ggml-base.en.bin` (or multilingual `ggml-base.bin`) from Hugging Face atomically
    /// into `~/Library/Application Support/open-learning-notes/models/`.
    @discardableResult
    public func downloadWhisperBaseModel(multilingual: Bool = false) async throws -> URL {
        let filename = multilingual ? "ggml-base.bin" : "ggml-base.en.bin"
        let sourceURLString = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(filename)"
        guard let sourceURL = URL(string: sourceURLString) else {
            throw VoicePipelineError.modelDownloadFailed(url: sourceURLString, message: "Invalid model URL.")
        }

        let modelsDir = Self.defaultWhisperModelsDirectory
        let destinationURL = modelsDir.appendingPathComponent(filename, isDirectory: false)
        let fm = FileManager.default

        do {
            try fm.createDirectory(at: modelsDir, withIntermediateDirectories: true)
        } catch {
            throw VoicePipelineError.modelDownloadFailed(
                url: sourceURLString,
                message: "Could not create models directory: \(error.localizedDescription)"
            )
        }

        let stagingURL = modelsDir.appendingPathComponent(".\(filename).part-\(UUID().uuidString)", isDirectory: false)
        defer {
            if fm.fileExists(atPath: stagingURL.path) {
                try? fm.removeItem(at: stagingURL)
            }
        }

        let downloadedTempURL: URL
        let response: URLResponse
        do {
            (downloadedTempURL, response) = try await URLSession.shared.download(from: sourceURL)
        } catch {
            throw VoicePipelineError.modelDownloadFailed(url: sourceURLString, message: error.localizedDescription)
        }
        defer {
            if fm.fileExists(atPath: downloadedTempURL.path) {
                try? fm.removeItem(at: downloadedTempURL)
            }
        }

        if let httpResponse = response as? HTTPURLResponse,
           !(200..<300).contains(httpResponse.statusCode) {
            throw VoicePipelineError.modelDownloadFailed(
                url: sourceURLString,
                message: "HTTP status \(httpResponse.statusCode)."
            )
        }

        do {
            let attributes = try fm.attributesOfItem(atPath: downloadedTempURL.path)
            let fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            guard fileSize >= Self.minimumValidModelBytes else {
                throw VoicePipelineError.modelDownloadFailed(
                    url: sourceURLString,
                    message: "Downloaded file was unexpectedly small (\(fileSize) bytes)."
                )
            }

            try fm.moveItem(at: downloadedTempURL, to: stagingURL)
            if fm.fileExists(atPath: destinationURL.path) {
                _ = try fm.replaceItemAt(destinationURL, withItemAt: stagingURL)
            } else {
                try fm.moveItem(at: stagingURL, to: destinationURL)
            }
            return destinationURL
        } catch let voiceErr as VoicePipelineError {
            throw voiceErr
        } catch {
            throw VoicePipelineError.modelDownloadFailed(
                url: sourceURLString,
                message: "Atomic save failed: \(error.localizedDescription)"
            )
        }
    }

    // MARK: - 3. Stage 1: Audio -> Raw Transcript (100% Siri-Free)

    /// Transcribes a local WAV recording using `whisper-cli` (Apple Silicon Metal GPU) first,
    /// falling back to BYOK Direct API (Gemini multimodal audio or OpenAI Whisper) if `whisper-cli`
    /// or its GGML model is unavailable.
    public func transcribeAudioFile(
        wavURL: URL,
        translateToEnglish: Bool = false
    ) async throws -> (transcript: String, engine: VoiceTranscriptionEngineKind, durationMs: Int) {
        let resolvedURL = wavURL.standardizedFileURL
        guard FileManager.default.fileExists(atPath: resolvedURL.path) else {
            throw VoicePipelineError.audioFileNotFound(path: resolvedURL.path)
        }

        let clock = ContinuousClock()
        let start = clock.now

        // Path 1: Local whisper-cli + GGML model (offline, Metal GPU accelerated)
        if let whisperBinary = await Self.resolveWhisperBinaryPath(),
           let whisperModel = Self.resolveWhisperModelPath(in: Self.defaultWhisperModelsDirectory)
        {
            let transcript = try await runLocalWhisperCLI(
                binaryPath: whisperBinary,
                modelPath: whisperModel,
                wavURL: resolvedURL,
                translateToEnglish: translateToEnglish
            )
            let elapsedMs = Self.durationMilliseconds(clock.now - start)
            return (transcript: transcript, engine: .localWhisperCLI, durationMs: elapsedMs)
        }

        // Path 2: BYOK Direct API fallback (Gemini inline_data audio/wav -> OpenAI Whisper)
        if let directResult = try await transcribeAudioViaDirectAPI(
            wavURL: resolvedURL,
            translateToEnglish: translateToEnglish
        ) {
            let elapsedMs = Self.durationMilliseconds(clock.now - start)
            return (transcript: directResult.transcript, engine: directResult.engine, durationMs: elapsedMs)
        }

        throw VoicePipelineError.noTranscriptionEngineAvailable(
            guidance: "No Siri-free transcription engine is ready. Install whisper-cpp (`brew install whisper-cpp`) and download `ggml-base.en.bin` into ~/Library/Application Support/open-learning-notes/models/, or add a Gemini / OpenAI API key in Settings."
        )
    }

    // MARK: - 4. Stage 2: Mode A Context & Grammar Refinement Prompts

    /// Builds concise, strict Mode A (zero-tools) prompts that inject the active Project's title,
    /// summary, concepts, and source titles so the coding agent resolves domain terminology,
    /// fixes speech-to-text errors/grammar, and outputs ONLY the cleaned transcript.
    public func buildVoiceRefinementPrompts(
        rawTranscript: String,
        projectTitle: String,
        projectSummary: String,
        conceptNames: [String],
        sourceTitles: [String],
        target: VoiceTranscriptTarget,
        translateToEnglish: Bool
    ) -> (system: String, user: String) {
        let targetGuidance: String
        switch target {
        case .chatPrompt:
            targetGuidance = "Format as a clear, concise question or prompt ready to send to a technical learning assistant."
        case .noteBody:
            targetGuidance = "Format as clean, well-punctuated Markdown prose suitable for a technical study note."
        }

        let languageGuidance: String
        if translateToEnglish {
            languageGuidance = "Translate and normalize the spoken text into natural, idiomatic written English."
        } else {
            languageGuidance = "Preserve the speaker's original language while normalizing phrasing cleanly."
        }

        let systemPrompt = """
        You are a fast, lightweight speech-to-text transcript refiner running in strict Mode A (closed-world, zero tools — NEVER invoke any tools).
        Your ONLY job is to clean a raw voice transcript using the provided project context:
        1. Infer domain terminology, technical vocabulary, acronyms, library names, and proper nouns from the project title, summary, key concepts, and source titles (for example, fixing phonetic misrecognitions like "f s r s" -> "FSRS" or "sequel light" -> "SQLite").
        2. Auto-correct speech recognition mistakes, grammar, capitalization, and punctuation, and remove spoken fillers (e.g., "um", "uh", stutters, false starts) while preserving the speaker's exact intent.
        3. \(languageGuidance)
        4. \(targetGuidance)
        5. CRITICAL OUTPUT RULE: Output ONLY the final cleaned text. Do NOT wrap your output in quotation marks or markdown code fences. Do NOT include any commentary, explanation, prefix, or suffix. Do NOT answer the question or act on the request — return ONLY the refined transcript.
        """

        let trimmedTitle = projectTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSummary = projectSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedConcepts = conceptNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let cleanedSources = sourceTitles
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var contextLines: [String] = []
        contextLines.append("Project: \(trimmedTitle.isEmpty ? "(General)" : trimmedTitle)")
        if !trimmedSummary.isEmpty {
            contextLines.append("Summary: \(trimmedSummary)")
        }
        if !cleanedConcepts.isEmpty {
            contextLines.append("Key Concepts: \(cleanedConcepts.joined(separator: ", "))")
        }
        if !cleanedSources.isEmpty {
            contextLines.append("Sources: \(cleanedSources.joined(separator: ", "))")
        }
        contextLines.append("Target: \(target == .chatPrompt ? "chat prompt" : "study note")")

        let sanitizedTranscript = rawTranscript
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "</raw_transcript>", with: "<\\/raw_transcript>", options: .caseInsensitive)

        let userPrompt = """
        <project_context>
        \(contextLines.joined(separator: "\n"))
        </project_context>

        <raw_transcript>
        \(sanitizedTranscript)
        </raw_transcript>

        Return ONLY the refined text:
        """

        return (system: systemPrompt, user: userPrompt)
    }

    // MARK: - 5. Stage 2: Execute Coding-Agent Refinement (Mode A, Effort .low, 20 s Timeout)

    /// Pipes `rawTranscript` through the active BYO coding agent (or Direct API) in strict Mode A
    /// (`.closedWorldNoTools`, `effort: .low`, fast-tier model, 20 s timeout) using active Project metadata.
    /// Gracefully returns `rawTranscript` unchanged (`polishedByModel: nil`) on empty output, timeout,
    /// or provider error so dictation never loses the user's words.
    public func refineVoiceTranscript(
        rawTranscript: String,
        notebookID: ULID?,
        target: VoiceTranscriptTarget,
        translateToEnglish: Bool = false,
        providerKind: ProviderKind? = nil,
        modelID: String? = nil
    ) async -> (refinedText: String, polishedByModel: String?, durationMs: Int) {
        let trimmedRaw = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRaw.isEmpty else {
            return (refinedText: "", polishedByModel: nil, durationMs: 0)
        }

        let clock = ContinuousClock()
        let start = clock.now

        // Gather lightweight project context (title, summary, top 15 concepts, top 10 sources)
        var projectTitle = ""
        var projectSummary = ""
        var conceptNames: [String] = []
        var sourceTitles: [String] = []

        if let notebookID {
            if let notebook = try? await knowledgeStore.fetchNotebook(id: notebookID) {
                projectTitle = notebook.title
                projectSummary = notebook.summary
            }
            if let concepts = try? await knowledgeStore.listConcepts(notebookID: notebookID) {
                conceptNames = concepts
                    .filter { $0.status != .rejected }
                    .sorted { $0.updatedAt > $1.updatedAt }
                    .prefix(15)
                    .map(\.canonicalName)
            }
            if let sources = try? await knowledgeStore.listSources(notebookID: notebookID) {
                sourceTitles = sources
                    .filter { $0.status != .archived }
                    .sorted { $0.updatedAt > $1.updatedAt }
                    .prefix(10)
                    .map(\.title)
            }
        }

        let prompts = buildVoiceRefinementPrompts(
            rawTranscript: trimmedRaw,
            projectTitle: projectTitle,
            projectSummary: projectSummary,
            conceptNames: conceptNames,
            sourceTitles: sourceTitles,
            target: target,
            translateToEnglish: translateToEnglish
        )

        let (effectiveProvider, effectiveFastModel) = await resolveFastVoiceRefinementProvider(
            requestedProvider: providerKind,
            requestedModelID: modelID
        )

        let turnID = UUID()
        let turnRequest = TurnRequest(
            turnID: turnID,
            notebookID: notebookID ?? ULID.generate(),
            sessionID: nil,
            modelID: effectiveFastModel,
            effort: .low,
            trustMode: .closedWorldNoTools,
            systemPrompt: prompts.system,
            userPrompt: prompts.user
        )

        do {
            let stream = try await orchestrator.executeInteractiveTurn(
                provider: effectiveProvider,
                request: turnRequest
            )
            let orchestratorRef = orchestrator
            let timeoutSec = Self.agentRefinementTimeoutSeconds

            let (rawOutput, activeModel): (String, String?) = try await withThrowingTaskGroup(
                of: (String, String?).self
            ) { group in
                group.addTask {
                    var accumulated = ""
                    var observedModel: String?
                    for try await event in stream {
                        try Task.checkCancellation()
                        switch event {
                        case .sessionInitialized(_, let model):
                            if let model, !model.isEmpty {
                                observedModel = model
                            }
                        case .textDelta(let delta):
                            accumulated += delta
                        case .thinkingDelta, .toolActivity, .warning, .structuredOutput, .completed:
                            break
                        }
                    }
                    return (accumulated, observedModel)
                }

                group.addTask {
                    try await Task.sleep(for: .seconds(timeoutSec))
                    if let adapter = await orchestratorRef.adapter(for: effectiveProvider) {
                        await adapter.cancel(turnID: turnID)
                    }
                    throw VoicePipelineError.whisperTimeout(timeoutSeconds: timeoutSec)
                }

                defer { group.cancelAll() }
                guard let result = try await group.next() else {
                    return ("", nil)
                }
                return result
            }

            let cleaned = Self.stripSurroundingQuotesAndFences(rawOutput)
            let elapsedMs = Self.durationMilliseconds(clock.now - start)

            guard !cleaned.isEmpty else {
                return (refinedText: trimmedRaw, polishedByModel: nil, durationMs: elapsedMs)
            }

            let resolvedModelLabel = activeModel ?? effectiveFastModel ?? effectiveProvider.rawValue
            return (refinedText: cleaned, polishedByModel: resolvedModelLabel, durationMs: elapsedMs)
        } catch {
            // Never lose dictated words on timeout or provider error.
            let elapsedMs = Self.durationMilliseconds(clock.now - start)
            return (refinedText: trimmedRaw, polishedByModel: nil, durationMs: elapsedMs)
        }
    }

    // MARK: - 6. Full 2-Stage End-to-End Voice Entry Point

    /// Runs Stage 1 (`transcribeAudioFile`) followed optionally by Stage 2 (`refineVoiceTranscript`)
    /// and returns both raw and polished transcripts with stage latency breakdowns.
    public func transcribeAndRefineVoice(
        wavURL: URL,
        notebookID: ULID?,
        target: VoiceTranscriptTarget,
        polishWithAgent: Bool = true,
        translateToEnglish: Bool = false,
        providerKind: ProviderKind? = nil,
        modelID: String? = nil
    ) async throws -> VoiceRefinementResult {
        let stage1 = try await transcribeAudioFile(
            wavURL: wavURL,
            translateToEnglish: translateToEnglish
        )

        guard polishWithAgent else {
            return VoiceRefinementResult(
                rawTranscript: stage1.transcript,
                refinedText: stage1.transcript,
                engineUsed: stage1.engine,
                polishedByModel: nil,
                transcribeMs: stage1.durationMs,
                polishMs: 0
            )
        }

        let stage2 = await refineVoiceTranscript(
            rawTranscript: stage1.transcript,
            notebookID: notebookID,
            target: target,
            translateToEnglish: translateToEnglish,
            providerKind: providerKind,
            modelID: modelID
        )

        return VoiceRefinementResult(
            rawTranscript: stage1.transcript,
            refinedText: stage2.refinedText,
            engineUsed: stage1.engine,
            polishedByModel: stage2.polishedByModel,
            transcribeMs: stage1.durationMs,
            polishMs: stage2.durationMs
        )
    }

    // MARK: - Deterministic Transcript Cleaners (Publicly Testable)

    /// Strips Whisper timestamps (`[00:00:00.000 --> 00:00:04.200]`), `[BLANK_AUDIO]`, `[MUSIC]`,
    /// other bracketed/parenthesized non-speech noise tokens, and collapses extra whitespace.
    public static func cleanWhisperTranscript(_ raw: String) -> String {
        var text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // Strip Whisper timestamps & bracketed non-speech tokens (e.g., [BLANK_AUDIO], [MUSIC], [00:00.00 --> 00:02.00])
        text = replacingRegex(#"\[[^\]]*\]"#, in: text, with: " ")

        // Strip parenthesized non-speech stage directions sometimes emitted by Whisper models
        text = replacingRegex(
            #"(?i)\((?:blank[\s_]?audio|music(?:\s+playing)?|applause|laughter|silence|inaudible|noise|background\s+noise|sighs?|coughs?|chuckles?|crosstalk|unintelligible)\)"#,
            in: text,
            with: " "
        )

        // Strip musical note spans or stray glyphs
        text = replacingRegex(#"♪[^♪]*♪|♪"#, in: text, with: " ")

        // Collapse all runs of whitespace/newlines to a single space
        text = replacingRegex(#"\s+"#, in: text, with: " ")

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Strips accidental markdown code fences or outer quotation marks emitted by an LLM refiner.
    public static func stripSurroundingQuotesAndFences(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        // Strip outer markdown code fence (e.g., ```text\n...\n``` or ```\n...\n```)
        if text.hasPrefix("```") {
            let lines = text.components(separatedBy: .newlines)
            if lines.count >= 2 {
                var bodyLines = Array(lines.dropFirst())
                if let last = bodyLines.last, last.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    bodyLines.removeLast()
                }
                text = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // Strip matching outer quotes (iteratively if nested once)
        let quotePairs: [(Character, Character)] = [
            ("\"", "\""),
            ("'", "'"),
            ("\u{201C}", "\u{201D}"),
            ("`", "`")
        ]
        var changed = true
        while changed && text.count >= 2 {
            changed = false
            for (open, close) in quotePairs {
                if text.first == open && text.last == close {
                    text.removeFirst()
                    text.removeLast()
                    text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    changed = true
                    break
                }
            }
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Internal / Private Helpers

    static func resolveWhisperBinaryPath() async -> String? {
        await VoiceCLIRunnerRegistry.shared.resolveExecutable(
            named: "whisper-cli",
            extraCandidatePaths: [
                "/opt/homebrew/bin/whisper-cli",
                "/usr/local/bin/whisper-cli"
            ]
        )
    }

    static func resolveWhisperModelPath(in directory: URL) -> String? {
        let fm = FileManager.default
        for name in preferredWhisperModelFilenames {
            let candidate = directory.appendingPathComponent(name, isDirectory: false)
            if isUsableModelFile(at: candidate, fileManager: fm) {
                return candidate.path
            }
        }

        guard let entries = try? fm.contentsOfDirectory(atPath: directory.path) else {
            return nil
        }

        let fallbackModels = entries
            .filter { $0.hasPrefix("ggml-") && $0.hasSuffix(".bin") }
            .sorted()

        for filename in fallbackModels {
            let candidate = directory.appendingPathComponent(filename, isDirectory: false)
            if isUsableModelFile(at: candidate, fileManager: fm) {
                return candidate.path
            }
        }
        return nil
    }

    private static func isUsableModelFile(at url: URL, fileManager: FileManager) -> Bool {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return false
        }
        if let attrs = try? fileManager.attributesOfItem(atPath: url.path),
           let size = (attrs[.size] as? NSNumber)?.int64Value,
           size > 0
        {
            return true
        }
        return false
    }

    private func runLocalWhisperCLI(
        binaryPath: String,
        modelPath: String,
        wavURL: URL,
        translateToEnglish: Bool
    ) async throws -> String {
        let modelFilename = URL(fileURLWithPath: modelPath).lastPathComponent.lowercased()
        let isEnglishOnlyModel = modelFilename.contains(".en.") || modelFilename.hasSuffix(".en.bin")

        var args: [String] = [
            "-m", modelPath,
            "-f", wavURL.path,
            "--no-timestamps",
            "-nt"
        ]

        if isEnglishOnlyModel {
            args.append(contentsOf: ["-l", "en"])
        } else {
            args.append(contentsOf: ["-l", "auto"])
            if translateToEnglish {
                args.append("-tr")
            }
        }

        var extraEnv: [String: String] = [:]
        if let tmpDir = ProcessInfo.processInfo.environment["TMPDIR"], !tmpDir.isEmpty {
            extraEnv["TMPDIR"] = tmpDir
        }

        let result: OneShotCLIResult
        do {
            result = try await VoiceCLIRunnerRegistry.shared.runner.runOneShot(
                provider: .localMLX,
                executablePath: binaryPath,
                arguments: args,
                stdinData: nil,
                trustMode: .closedWorldNoTools,
                timeoutSeconds: Self.whisperTimeoutSeconds,
                extraEnvironment: extraEnv
            )
        } catch let providerError as ProviderError {
            if case .timeout(_, let timeoutSec) = providerError {
                throw VoicePipelineError.whisperTimeout(timeoutSeconds: timeoutSec)
            }
            throw VoicePipelineError.whisperExecutionFailed(
                exitCode: nil,
                message: providerError.localizedDescription
            )
        }

        guard result.exitStatus.isSuccess else {
            throw VoicePipelineError.whisperExecutionFailed(
                exitCode: result.exitStatus.exitCode,
                message: result.stderrTail
            )
        }

        let rawStdout = String(decoding: result.stdout, as: UTF8.self)
        let cleaned = Self.cleanWhisperTranscript(rawStdout)
        guard !cleaned.isEmpty else {
            throw VoicePipelineError.emptyTranscript
        }
        return cleaned
    }

    func transcribeAudioViaDirectAPI(
        wavURL: URL,
        translateToEnglish: Bool
    ) async throws -> (transcript: String, engine: VoiceTranscriptionEngineKind)? {
        if let geminiKey = try? await apiKeyStore.apiKey(for: .gemini),
           !geminiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            let transcript = try await transcribeWithGeminiDirectAPI(
                wavURL: wavURL,
                apiKey: geminiKey.trimmingCharacters(in: .whitespacesAndNewlines),
                translateToEnglish: translateToEnglish
            )
            return (transcript: transcript, engine: .directAPIGemini)
        }

        if let openAIKey = try? await apiKeyStore.apiKey(for: .openAI),
           !openAIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            let transcript = try await transcribeWithOpenAIDirectAPI(
                wavURL: wavURL,
                apiKey: openAIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            return (transcript: transcript, engine: .directAPIOpenAI)
        }

        return nil
    }

    private func transcribeWithGeminiDirectAPI(
        wavURL: URL,
        apiKey: String,
        translateToEnglish: Bool
    ) async throws -> String {
        let audioData: Data
        do {
            audioData = try Data(contentsOf: wavURL)
        } catch {
            throw VoicePipelineError.audioFileNotFound(path: wavURL.path)
        }

        let endpoint = DirectAPIProvider.gemini.defaultBaseURL
            .appendingPathComponent("v1beta/models/gemini-2.5-flash:generateContent")

        let instruction = translateToEnglish
            ? "Transcribe and translate the spoken audio into natural written English. Return ONLY the transcript text with no quotes or commentary."
            : "Transcribe the spoken audio accurately in its original language. Return ONLY the transcript text with no quotes or commentary."

        let payload: [String: Any] = [
            "contents": [
                [
                    "role": "user",
                    "parts": [
                        ["text": instruction],
                        [
                            "inline_data": [
                                "mime_type": "audio/wav",
                                "data": audioData.base64EncodedString()
                            ]
                        ]
                    ]
                ]
            ],
            "generationConfig": [
                "temperature": 0.0
            ]
        ]

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = Self.whisperTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])

        let response = try await directAPIHTTPClient.data(for: request)
        guard (200..<300).contains(response.statusCode) else {
            let errBody = String(decoding: response.body.prefix(512), as: UTF8.self)
            throw VoicePipelineError.directAPITranscriptionFailed(
                provider: .gemini,
                statusCode: response.statusCode,
                message: errBody.isEmpty ? "Request failed." : errBody
            )
        }

        guard let root = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let firstCandidate = candidates.first,
              let content = firstCandidate["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]]
        else {
            throw VoicePipelineError.directAPITranscriptionFailed(
                provider: .gemini,
                statusCode: response.statusCode,
                message: "Unexpected Gemini audio response payload."
            )
        }

        let rawText = parts.compactMap { $0["text"] as? String }.joined(separator: " ")
        let cleaned = Self.stripSurroundingQuotesAndFences(Self.cleanWhisperTranscript(rawText))
        guard !cleaned.isEmpty else {
            throw VoicePipelineError.emptyTranscript
        }
        return cleaned
    }

    private func transcribeWithOpenAIDirectAPI(
        wavURL: URL,
        apiKey: String
    ) async throws -> String {
        let audioData: Data
        do {
            audioData = try Data(contentsOf: wavURL)
        } catch {
            throw VoicePipelineError.audioFileNotFound(path: wavURL.path)
        }

        let endpoint = DirectAPIProvider.openAI.defaultBaseURL
            .appendingPathComponent("v1/audio/transcriptions")

        let boundary = "Boundary-OLN-\(UUID().uuidString)"
        var body = Data()

        func appendString(_ string: String) {
            body.append(Data(string.utf8))
        }

        // Field: model=whisper-1
        appendString("--\(boundary)\r\n")
        appendString("Content-Disposition: form-data; name=\"model\"\r\n\r\n")
        appendString("whisper-1\r\n")

        // Field: response_format=json
        appendString("--\(boundary)\r\n")
        appendString("Content-Disposition: form-data; name=\"response_format\"\r\n\r\n")
        appendString("json\r\n")

        // File field: file=@recording.wav
        let filename = wavURL.lastPathComponent.isEmpty ? "recording.wav" : wavURL.lastPathComponent
        appendString("--\(boundary)\r\n")
        appendString("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n")
        appendString("Content-Type: audio/wav\r\n\r\n")
        body.append(audioData)
        appendString("\r\n--\(boundary)--\r\n")

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = Self.whisperTimeoutSeconds
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let response = try await directAPIHTTPClient.data(for: request)
        guard (200..<300).contains(response.statusCode) else {
            let errBody = String(decoding: response.body.prefix(512), as: UTF8.self)
            throw VoicePipelineError.directAPITranscriptionFailed(
                provider: .openAI,
                statusCode: response.statusCode,
                message: errBody.isEmpty ? "Request failed." : errBody
            )
        }

        guard let root = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
              let rawText = root["text"] as? String
        else {
            throw VoicePipelineError.directAPITranscriptionFailed(
                provider: .openAI,
                statusCode: response.statusCode,
                message: "Unexpected OpenAI Whisper response payload."
            )
        }

        let cleaned = Self.cleanWhisperTranscript(rawText)
        guard !cleaned.isEmpty else {
            throw VoicePipelineError.emptyTranscript
        }
        return cleaned
    }

    private func resolveFastVoiceRefinementProvider(
        requestedProvider: ProviderKind?,
        requestedModelID: String?
    ) async -> (provider: ProviderKind, modelID: String?) {
        let (provider, baseModel) = await resolveProviderForTurn(
            requestedProvider: requestedProvider,
            requestedModelID: requestedModelID
        )

        // Honor explicit caller model override if provided
        if let requestedModelID {
            let trimmed = requestedModelID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return (provider, trimmed)
            }
        }

        // Otherwise select the fast tier for ultra-low latency voice refinement
        switch provider {
        case .antigravity:
            if let baseModel, !baseModel.isEmpty,
               (baseModel.localizedCaseInsensitiveContains("flash") || baseModel.lowercased().hasSuffix("-low"))
            {
                return (provider, baseModel)
            }
            return (provider, "gemini-3.8-flash")

        case .claudeCode:
            if let baseModel, !baseModel.isEmpty {
                let lower = baseModel.lowercased()
                // Downgrade heavy Opus selections to fast Haiku for sub-second voice cleanup
                if lower.contains("opus") {
                    return (provider, "haiku")
                }
                return (provider, baseModel)
            }
            return (provider, "haiku")

        case .directAPI:
            if let baseModel, !baseModel.isEmpty {
                return (provider, baseModel)
            }
            return (provider, providerSelection.directAPIProvider.defaultFastModelID)

        case .codex, .acpGeneric, .localMLX:
            if let baseModel, !baseModel.isEmpty {
                return (provider, baseModel)
            }
            if let adapter = await orchestrator.adapter(for: provider) {
                let defaultFast = await adapter.capabilities.defaultFastModelID
                return (provider, defaultFast)
            }
            return (provider, nil)
        }
    }

    private func hasConfiguredDirectAPIKey(for provider: DirectAPIProvider) async -> Bool {
        guard let key = try? await apiKeyStore.apiKey(for: provider) else {
            return false
        }
        return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func checkAgentPolishReadiness() async -> Bool {
        var candidates: [ProviderKind] = [providerSelection.providerKind]
        for fallback in [ProviderKind.antigravity, .claudeCode, .directAPI, .codex, .acpGeneric, .localMLX] {
            if !candidates.contains(fallback) {
                candidates.append(fallback)
            }
        }

        for candidate in candidates {
            guard let adapter = await orchestrator.adapter(for: candidate) else { continue }
            if adapter is AntigravityAdapter {
                if await VoiceCLIRunnerRegistry.shared.resolveExecutable(named: "agy") != nil {
                    return true
                }
            } else if adapter is ClaudeCodeAdapter {
                if await VoiceCLIRunnerRegistry.shared.resolveExecutable(named: "claude") != nil {
                    return true
                }
            } else if adapter is DirectAPIAdapter {
                for apiProvider in DirectAPIProvider.allCases {
                    if await hasConfiguredDirectAPIKey(for: apiProvider) {
                        return true
                    }
                }
            } else {
                // Custom or mock adapter registered directly in orchestrator
                return true
            }
        }
        return false
    }

    private static func makeVoiceStatusSummary(
        preferredEngine: VoiceTranscriptionEngineKind,
        whisperBinaryPath: String?,
        whisperModelPath: String?,
        isAgentPolishReady: Bool
    ) -> String {
        let polishSuffix = isAgentPolishReady ? " + Agent Polish" : ""
        switch preferredEngine {
        case .localWhisperCLI:
            let modelName = whisperModelPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "whisper"
            return "Local Whisper Ready (\(modelName))\(polishSuffix)"
        case .directAPIGemini:
            return "Direct API Audio Ready (Gemini)\(polishSuffix)"
        case .directAPIOpenAI:
            return "Direct API Audio Ready (OpenAI Whisper)\(polishSuffix)"
        case .appleSpeech:
            return "Apple Speech Dictation\(polishSuffix)"
        case .unavailable:
            if whisperBinaryPath != nil && whisperModelPath == nil {
                return "whisper-cli installed — download ggml-base.en.bin to enable offline voice"
            }
            if whisperBinaryPath == nil && whisperModelPath != nil {
                return "Whisper model found — install whisper-cpp (`brew install whisper-cpp`) to enable offline voice"
            }
            return "Install whisper-cpp (`brew install whisper-cpp`) or add a Gemini/OpenAI API key for Siri-free dictation"
        }
    }

    private static func replacingRegex(_ pattern: String, in text: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
    }
}
