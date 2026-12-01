import CoreEngine
import CoreModels
import Foundation
import LLMBackends
import StorageEngine
import Testing

@Suite("Voice Pipeline & Mode A Coding-Agent Refinement")
struct VoicePipelineTests {

    // MARK: - 1. Prompt Builder Verification

    @Test("buildVoiceRefinementPrompts injects project title, summary, concepts, sources, target, and anti-commentary rules")
    func buildVoiceRefinementPromptsInjectsFullProjectContext() async throws {
        let harness = try TestEngineHarness.make()
        defer { harness.cleanup() }

        let prompts = await harness.engine.buildVoiceRefinementPrompts(
            rawTranscript: "um explain how f s r s schedules cards in sequel light",
            projectTitle: "Local Retrieval & Spaced Repetition",
            projectSummary: "Building an Apple Silicon SQLite knowledge vault with FSRS-6 and hybrid FTS5+vDSP search.",
            conceptNames: ["FSRS-6", "SQLite WAL", "Hybrid RRF"],
            sourceTitles: ["FSRS Algorithm Specification", "SQLite FTS5 Guide"],
            target: .chatPrompt,
            translateToEnglish: true
        )

        #expect(prompts.system.contains("Mode A"))
        #expect(prompts.system.contains("zero tools"))
        #expect(prompts.system.contains("ONLY"))
        #expect(prompts.system.contains("Do NOT answer the question"))
        #expect(prompts.system.contains("Do NOT wrap your output in quotation marks"))
        #expect(prompts.system.contains("natural, idiomatic written English"))

        #expect(prompts.user.contains("Project: Local Retrieval & Spaced Repetition"))
        #expect(prompts.user.contains("Summary: Building an Apple Silicon SQLite knowledge vault with FSRS-6 and hybrid FTS5+vDSP search."))
        #expect(prompts.user.contains("Key Concepts: FSRS-6, SQLite WAL, Hybrid RRF"))
        #expect(prompts.user.contains("Sources: FSRS Algorithm Specification, SQLite FTS5 Guide"))
        #expect(prompts.user.contains("Target: chat prompt"))
        #expect(prompts.user.contains("um explain how f s r s schedules cards in sequel light"))

        let notePrompts = await harness.engine.buildVoiceRefinementPrompts(
            rawTranscript: "les cartes fsrs",
            projectTitle: "Spaced Repetition",
            projectSummary: "",
            conceptNames: [],
            sourceTitles: [],
            target: .noteBody,
            translateToEnglish: false
        )
        #expect(notePrompts.system.contains("Preserve the speaker's original language"))
        #expect(notePrompts.system.contains("Markdown prose"))
        #expect(notePrompts.user.contains("Target: study note"))
    }

    // MARK: - 2. Stage 2 Refinement via Mock LLM Provider Adapter

    @Test("refineVoiceTranscript runs in Mode A (.closedWorldNoTools), effort .low, strips quotes/fences, and injects notebook context")
    func refineVoiceTranscriptModeAAndStripsQuotes() async throws {
        let harness = try TestEngineHarness.make()
        defer { harness.cleanup() }

        let notebookDTO = try await harness.engine.createNotebook(
            CreateNotebookRequestDTO(
                title: "Swift 6 Concurrency Vault",
                summary: "Strict concurrency, actors, Sendable isolation, and SQLite FTS5 indexing."
            )
        )

        let concept = Concept(
            notebookID: notebookDTO.id,
            slug: "sendable-isolation",
            canonicalName: "Sendable Isolation",
            summary: "Compile-time data-race safety across actor boundaries."
        )
        try await harness.engine.knowledgeStore.upsertConcept(concept)

        _ = try await harness.engine.pinMarkdownSource(
            notebookID: notebookDTO.id,
            title: "SE-0414 Region-Based Isolation",
            markdown: "# Region-Based Isolation\n\nSwift 6 proves transfer safety at compile time."
        )

        await harness.llmAdapter.setStreamScript([
            .sessionInitialized(sessionID: "voice-sess-1", model: "mock-haiku"),
            .textDelta("```markdown\n\"How does Sendable Isolation interact with SE-0414 in Swift 6?\"\n```"),
            .completed(sessionID: "voice-sess-1", usage: nil, durationMs: 42)
        ])

        let result = await harness.engine.refineVoiceTranscript(
            rawTranscript: "uh how does send able isolation interact with s e 0414 in swift six",
            notebookID: notebookDTO.id,
            target: .chatPrompt,
            translateToEnglish: false
        )

        #expect(result.refinedText == "How does Sendable Isolation interact with SE-0414 in Swift 6?")
        #expect(result.polishedByModel == "mock-haiku")
        #expect(result.durationMs >= 0)

        let capturedRequest = try #require(await harness.llmAdapter.lastStreamRequest)
        #expect(capturedRequest.trustMode == .closedWorldNoTools)
        #expect(capturedRequest.effort == .low)
        #expect(capturedRequest.sessionID == nil)
        #expect(capturedRequest.userPrompt.contains("Swift 6 Concurrency Vault"))
        #expect(capturedRequest.userPrompt.contains("Strict concurrency, actors, Sendable isolation"))
        #expect(capturedRequest.userPrompt.contains("Sendable Isolation"))
        #expect(capturedRequest.userPrompt.contains("SE-0414 Region-Based Isolation"))
    }

    @Test("refineVoiceTranscript falls back gracefully to rawTranscript on provider error or empty response")
    func refineVoiceTranscriptGracefulFallbackOnError() async throws {
        let harness = try TestEngineHarness.make()
        defer { harness.cleanup() }

        let raw = "explain how sqlite wal mode prevents reader blocking"

        await harness.llmAdapter.setStreamScript(
            [],
            error: ProviderError.networkError(
                provider: .claudeCode,
                statusCode: 503,
                message: "Upstream unavailable"
            )
        )

        let failedResult = await harness.engine.refineVoiceTranscript(
            rawTranscript: raw,
            notebookID: nil,
            target: .chatPrompt
        )

        #expect(failedResult.refinedText == raw)
        #expect(failedResult.polishedByModel == nil)

        // Also verify empty LLM output preserves raw transcript unchanged
        await harness.llmAdapter.setStreamScript([
            .sessionInitialized(sessionID: "voice-empty", model: "mock-sonnet"),
            .textDelta("   \"\"   "),
            .completed(sessionID: "voice-empty", usage: nil, durationMs: 5)
        ])

        let emptyResult = await harness.engine.refineVoiceTranscript(
            rawTranscript: raw,
            notebookID: nil,
            target: .noteBody
        )
        #expect(emptyResult.refinedText == raw)
        #expect(emptyResult.polishedByModel == nil)
    }

    // MARK: - 3. Deterministic Whisper Transcript Cleaner

    @Test("cleanWhisperTranscript strips [BLANK_AUDIO], timestamps, noise tokens, and collapses whitespace")
    func cleanWhisperTranscriptStripsNoiseAndTimestamps() {
        let noisy = """
        [00:00:00.000 --> 00:00:02.500]   [BLANK_AUDIO]
        [00:00:02.500 --> 00:00:06.100]  Explain   FSRS-6   [MUSIC]  scheduling
        [00:00:06.100 --> 00:00:09.000]  in   SQLite.   (applause)  ♪ intro ♪  [NOISE]
        """

        let cleaned = OpenLearningCoreEngine.cleanWhisperTranscript(noisy)
        #expect(cleaned == "Explain FSRS-6 scheduling in SQLite.")

        let blankOnly = "  [BLANK_AUDIO]  [00:00:00.000 --> 00:00:01.000]  [SILENCE]  "
        #expect(OpenLearningCoreEngine.cleanWhisperTranscript(blankOnly).isEmpty)

        let quoted = "```\n\"Hello, FSRS!\"\n```"
        #expect(OpenLearningCoreEngine.stripSurroundingQuotesAndFences(quoted) == "Hello, FSRS!")
    }

    // MARK: - 4. Host Readiness Detection (`whisper-cli` + `ggml-base.en.bin`)

    @Test("voicePipelineStatus detects installed whisper-cli and ggml-base.en.bin on this Mac")
    func voicePipelineStatusDetectsLocalWhisperOnHost() async throws {
        let harness = try TestEngineHarness.make()
        defer { harness.cleanup() }

        let status = await harness.engine.voicePipelineStatus()

        #expect(status.isWhisperReady == true)
        #expect(status.preferredEngine == .localWhisperCLI)
        #expect(status.whisperBinaryPath != nil)
        #expect(status.whisperBinaryPath?.hasSuffix("whisper-cli") == true)
        #expect(status.whisperModelPath != nil)
        #expect(status.whisperModelPath?.hasSuffix("ggml-base.en.bin") == true)
        #expect(status.isAgentPolishReady == true)
        #expect(status.statusSummary.contains("Local Whisper Ready"))
    }
}
