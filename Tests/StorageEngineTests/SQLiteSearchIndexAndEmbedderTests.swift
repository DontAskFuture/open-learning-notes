import Accelerate
import CoreModels
import Foundation
import StorageEngine
import Testing

@Suite("LocalAppleEmbedder & SQLiteSearchIndex Hybrid RRF, Toggling, Boosting & <15 ms Benchmark")
struct SQLiteSearchIndexAndEmbedderTests {
    private func makeChunkRecord(
        notebookID: ULID,
        sourceID: ULID,
        snapshotID: ULID = .generate(),
        trustTier: CorpusTrustTier = .pinnedAuthoritative,
        sourceTitle: String = "Docs",
        headingPath: String = "Section",
        chunkIndex: Int = 0,
        text: String,
        tokenCount: Int? = nil,
        embedding: [Float]
    ) -> IndexedChunkRecord {
        let count = tokenCount ?? max(1, text.split(separator: " ").count)
        let chunk = SourceChunk(
            snapshotID: snapshotID,
            sourceID: sourceID,
            notebookID: notebookID,
            trustTier: trustTier,
            headingPath: headingPath,
            chunkIndex: chunkIndex,
            charStart: 0,
            charEnd: text.count,
            text: text,
            textSHA256: MarkdownVaultManager.sha256Hex(Data(text.utf8)),
            tokenCount: min(count, 400)
        )
        return IndexedChunkRecord(chunk: chunk, sourceTitle: sourceTitle, embedding: embedding)
    }

    @Test("VectorCodec int8 scalar quantization preserves >0.999 cosine similarity vs float32")
    func vectorCodecQuantizationFidelity() async throws {
        let embedder = LocalAppleEmbedder()
        let vec = try await embedder.embed(text: "URLSession HTTP/3 streaming and GRDB SQLite WAL concurrency")

        let f32Data = VectorCodec.encodeFloat32(vec)
        let decodedF32 = try VectorCodec.decodeFloat32(f32Data, expectedDimension: 384)
        #expect(decodedF32 == vec)

        let int8Data = VectorCodec.quantizeInt8(vec)
        #expect(int8Data.count == 4 + 384)
        let decodedInt8 = try VectorCodec.dequantizeInt8(int8Data, expectedDimension: 384)
        let sim = LocalAppleEmbedder.cosineSimilarity(vec, decodedInt8)
        #expect(sim > 0.999)
    }

    @Test("LocalAppleEmbedder is deterministic, 384-d L2-normalized, <5 ms fast, and accurate on technical identifiers")
    func localAppleEmbedderQualityAndLatency() async throws {
        let embedderA = LocalAppleEmbedder()
        let embedderB = LocalAppleEmbedder()

        let urlSessionDoc = "URLSession async bytes streaming handles HTTP conditional ETag and If-None-Match headers."
        let grdbDoc = "GRDB DatabasePool manages concurrent SQLite WAL readers and transactional writers."
        let fsrsDoc = "FSRS spaced repetition tracks memory stability, difficulty, and forgetting curve retrievability."
        let textKitDoc = "TextKit 2 NSTextLayoutManager renders viewport markdown paragraphs at sub-8ms keystroke latency."

        let v1a = try await embedderA.embed(text: urlSessionDoc)
        let v1b = try await embedderB.embed(text: urlSessionDoc)
        #expect(v1a.count == 384)
        #expect(v1a == v1b) // 100% deterministic across independent instances!

        // L2 unit norm check
        var normSq: Float = 0
        vDSP_svesq(v1a, 1, &normSq, vDSP_Length(v1a.count))
        #expect(abs(sqrt(normSq) - 1.0) < 0.0005)

        // Technical identifier retrieval checks
        let vURL = try await embedderA.embed(text: "URLSession")
        let vGRDB = try await embedderA.embed(text: "GRDB")
        let vFSRS = try await embedderA.embed(text: "FSRS")
        let vTextKit = try await embedderA.embed(text: "TextKit")

        let docs = [
            ("urlsession", try await embedderA.embed(text: urlSessionDoc)),
            ("grdb", try await embedderA.embed(text: grdbDoc)),
            ("fsrs", try await embedderA.embed(text: fsrsDoc)),
            ("textkit", try await embedderA.embed(text: textKitDoc))
        ]

        func topMatch(for queryVec: [Float]) -> String {
            docs.max { VectorCodec.dotProduct(queryVec, $0.1) < VectorCodec.dotProduct(queryVec, $1.1) }!.0
        }

        #expect(topMatch(for: vURL) == "urlsession")
        #expect(topMatch(for: vGRDB) == "grdb")
        #expect(topMatch(for: vFSRS) == "fsrs")
        #expect(topMatch(for: vTextKit) == "textkit")

        // Empty text returns zero vector without NaNs
        let emptyVec = try await embedderA.embed(text: "   \n\t  ")
        #expect(emptyVec.count == 384)
        #expect(emptyVec.allSatisfy { $0 == 0.0 })

        // Warm latency check (<5 ms per embedding)
        let sampleTexts = [urlSessionDoc, grdbDoc, fsrsDoc, textKitDoc]
        let iterations = 40
        let start = ContinuousClock.now
        for i in 0..<iterations {
            _ = try await embedderA.embed(text: sampleTexts[i % sampleTexts.count])
        }
        let elapsed = ContinuousClock.now - start
        let avgMs = (Double(elapsed.components.seconds) * 1_000.0 + Double(elapsed.components.attoseconds) / 1e15) / Double(iterations)
        #expect(avgMs < 5.0, "Expected <5 ms per embedding, got \(String(format: "%.3f", avgMs)) ms")

        // State 1 Deep Idle resource unloading & deterministic lazy reload
        await embedderA.unloadResources()
        #expect(await embedderA.hasLoadedResources() == false)
        let v1Reloaded = try await embedderA.embed(text: urlSessionDoc)
        #expect(v1Reloaded == v1a)

        // Optional CoreML .mlmodelc hook surfaces clean StorageError when bundle doesn't exist
        let missingCoreML = LocalAppleEmbedder(
            coreMLConfiguration: CoreMLEmbedderConfiguration(
                compiledModelURL: URL(fileURLWithPath: "/nonexistent/bge-small.mlmodelc")
            )
        )
        await #expect(throws: StorageError.self) {
            _ = try await missingCoreML.embed(text: "test")
        }
    }

    @Test("Hybrid RRF (k=60) fuses FTS5 BM25 + SIMD cosine, boosts Tier 1, enforces source toggle and includeUserNotes")
    func hybridRRFBoostingAndFiltering() async throws {
        let index = try SQLiteSearchIndex(inMemory: true)
        let embedder = LocalAppleEmbedder()
        let notebookID = ULID.generate()

        let pinnedSourceID = ULID.generate()
        let supplementalSourceID = ULID.generate()
        let userNoteSourceID = ULID.generate()

        // Identical text in Tier 1 vs Tier 2 proves Tier 1 pinned_authoritative (1.15x) strictly outranks Tier 2 (1.0x)
        let sharedText = "Swift actors provide data race isolation while permitting reentrant suspension across await."
        let sharedVec = try await embedder.embed(text: sharedText)

        let pinnedRecord = makeChunkRecord(
            notebookID: notebookID,
            sourceID: pinnedSourceID,
            trustTier: .pinnedAuthoritative,
            sourceTitle: "Swift 6 Official Spec",
            headingPath: "Actors > Reentrancy",
            text: sharedText,
            embedding: sharedVec
        )
        let supplementalRecord = makeChunkRecord(
            notebookID: notebookID,
            sourceID: supplementalSourceID,
            trustTier: .supplementalReading,
            sourceTitle: "Community Blog Post",
            headingPath: "Actors > Reentrancy",
            text: sharedText,
            embedding: sharedVec
        )
        let noteText = "My personal note on Swift actors reentrancy and await suspension edge cases."
        let userNoteRecord = makeChunkRecord(
            notebookID: notebookID,
            sourceID: userNoteSourceID,
            trustTier: .userNote,
            sourceTitle: "actor-reentrancy.md",
            headingPath: "Personal Notes",
            text: noteText,
            embedding: try await embedder.embed(text: noteText)
        )

        try await index.indexChunks([supplementalRecord, pinnedRecord, userNoteRecord])

        let queryText = "Swift actors reentrant suspension await"
        let queryVec = try await embedder.embed(text: queryText)

        // 1. Default search excludes user notes & boosts Tier 1 above Tier 2
        let defaultHits = try await index.hybridSearch(
            HybridSearchQuery(
                notebookID: notebookID,
                queryText: queryText,
                allowedSourceIDs: nil,
                allowedTrustTiers: [.pinnedAuthoritative, .supplementalReading],
                includeUserNotes: false,
                limit: 10,
                rrfK: 60.0
            ),
            queryEmbedding: queryVec
        )
        #expect(defaultHits.count == 2)
        #expect(defaultHits[0].trustTier == .pinnedAuthoritative)
        #expect(defaultHits[1].trustTier == .supplementalReading)
        #expect(defaultHits[0].rrfScore > defaultHits[1].rrfScore)
        #expect(defaultHits[0].bm25Score != nil)
        #expect(defaultHits[0].vectorSimilarity != nil)

        // 2. Enabling includeUserNotes surfaces Tier 3 user_note chunks
        let withNotesHits = try await index.hybridSearch(
            HybridSearchQuery(
                notebookID: notebookID,
                queryText: queryText,
                includeUserNotes: true,
                limit: 10
            ),
            queryEmbedding: queryVec
        )
        #expect(withNotesHits.count == 3)
        #expect(withNotesHits.contains { $0.trustTier == .userNote })

        // 3. Live allowedSourceIDs toggle immediately excludes unchecked sources
        let toggledHits = try await index.hybridSearch(
            HybridSearchQuery(
                notebookID: notebookID,
                queryText: queryText,
                allowedSourceIDs: [supplementalSourceID],
                includeUserNotes: true,
                limit: 10
            ),
            queryEmbedding: queryVec
        )
        #expect(toggledHits.count == 1)
        #expect(toggledHits[0].sourceID == supplementalSourceID)

        // Empty allowedSourceIDs returns zero hits
        let emptyScopeHits = try await index.hybridSearch(
            HybridSearchQuery(notebookID: notebookID, queryText: queryText, allowedSourceIDs: []),
            queryEmbedding: queryVec
        )
        #expect(emptyScopeHits.isEmpty)

        // 4. Special punctuation / FTS5 operators never throw syntax errors
        let specialQueryHits = try await index.hybridSearch(
            HybridSearchQuery(notebookID: notebookID, queryText: "Swift++ \"actors\" (reentrant?) NOT OR -await!"),
            queryEmbedding: queryVec
        )
        #expect(!specialQueryHits.isEmpty)
    }

    @Test("Targeted section re-indexing, token<=400 guard, centroid/concept caches, and model upgrade rebuild")
    func targetedReindexCachesAndGuards() async throws {
        let index = try SQLiteSearchIndex(inMemory: true)
        let embedder = LocalAppleEmbedder()
        let notebookID = ULID.generate()
        let sourceID = ULID.generate()
        let snapshotID = ULID.generate()

        // 1. Token count > 400 is rejected
        let oversizedChunk = SourceChunk(
            snapshotID: snapshotID,
            sourceID: sourceID,
            notebookID: notebookID,
            trustTier: .pinnedAuthoritative,
            headingPath: "Huge",
            chunkIndex: 0,
            charStart: 0,
            charEnd: 2000,
            text: "Too many tokens",
            textSHA256: "sha",
            tokenCount: 401
        )
        let dummyVec = try await embedder.embed(text: "Too many tokens")
        await #expect(throws: StorageError.self) {
            try await index.indexChunks([IndexedChunkRecord(chunk: oversizedChunk, sourceTitle: "Doc", embedding: dummyVec)])
        }

        // 2. Targeted section re-indexing updates ONLY mutated headingPath
        let secA = makeChunkRecord(
            notebookID: notebookID,
            sourceID: sourceID,
            snapshotID: snapshotID,
            headingPath: "Section A",
            text: "Alpha immutable section about Sendable value semantics.",
            embedding: try await embedder.embed(text: "Alpha immutable section about Sendable value semantics.")
        )
        let secBOld = makeChunkRecord(
            notebookID: notebookID,
            sourceID: sourceID,
            snapshotID: snapshotID,
            headingPath: "Section B",
            text: "Legacy deprecated GCD dispatch barrier explanation.",
            embedding: try await embedder.embed(text: "Legacy deprecated GCD dispatch barrier explanation.")
        )
        try await index.indexChunks([secA, secBOld])

        let secBNew = makeChunkRecord(
            notebookID: notebookID,
            sourceID: sourceID,
            snapshotID: snapshotID,
            headingPath: "Section B",
            text: "Modern Swift 6 Mutex and Actor isolation replacement.",
            embedding: try await embedder.embed(text: "Modern Swift 6 Mutex and Actor isolation replacement.")
        )
        try await index.replaceChunks(
            forSnapshotID: snapshotID,
            headingPaths: ["Section B"],
            chunks: [secBNew]
        )

        #expect(try await index.chunkCount(notebookID: notebookID) == 2)
        let oldQueryHits = try await index.hybridSearch(
            HybridSearchQuery(notebookID: notebookID, queryText: "deprecated GCD dispatch barrier"),
            queryEmbedding: nil
        )
        #expect(oldQueryHits.isEmpty)

        let intactSecAHits = try await index.hybridSearch(
            HybridSearchQuery(notebookID: notebookID, queryText: "Sendable value semantics"),
            queryEmbedding: nil
        )
        #expect(intactSecAHits.count == 1)
        #expect(intactSecAHits[0].headingPath == "Section A")

        let newSecBHits = try await index.hybridSearch(
            HybridSearchQuery(notebookID: notebookID, queryText: "Mutex Actor isolation"),
            queryEmbedding: nil
        )
        #expect(newSecBHits.count == 1)
        #expect(newSecBHits[0].headingPath == "Section B")

        // 3. NotebookCentroidCache & ConceptEmbeddingCache keyed by embedding_model_id
        let conceptID = ULID.generate()
        try await index.updateNotebookCentroid(notebookID: notebookID, centroid: dummyVec, modelID: "model-v1")
        try await index.upsertConceptEmbedding(conceptID: conceptID, notebookID: notebookID, embedding: dummyVec, modelID: "model-v1")

        let fetchedCentroid = try await index.fetchNotebookCentroid(notebookID: notebookID, modelID: "model-v1")
        #expect(fetchedCentroid?.count == 384)
        #expect(try await index.fetchNotebookCentroid(notebookID: notebookID, modelID: "model-v2") == nil)

        let conceptMap = try await index.fetchConceptEmbeddings(notebookID: notebookID, modelID: "model-v1")
        #expect(conceptMap[conceptID]?.count == 384)

        // 4. shrinkMemory clears cached SIMD matrices without losing hybrid searchability
        await index.shrinkMemory()
        let postShrinkHits = try await index.hybridSearch(
            HybridSearchQuery(notebookID: notebookID, queryText: "Mutex Actor"),
            queryEmbedding: try await embedder.embed(text: "Mutex Actor")
        )
        #expect(postShrinkHits.count == 2)
        #expect(postShrinkHits[0].headingPath == "Section B")
        #expect(postShrinkHits[0].bm25Score != nil)
        #expect(postShrinkHits[0].vectorSimilarity != nil)
        #expect(postShrinkHits[0].rrfScore > postShrinkHits[1].rrfScore)

        let postShrinkTop1 = try await index.hybridSearch(
            HybridSearchQuery(notebookID: notebookID, queryText: "Mutex Actor", limit: 1),
            queryEmbedding: try await embedder.embed(text: "Mutex Actor")
        )
        #expect(postShrinkTop1.count == 1)
        #expect(postShrinkTop1[0].headingPath == "Section B")

        // 5. Model upgrade via wipeAndRebuild transitions cleanly to 512-d vectors
        let vec512 = VectorCodec.l2Normalize((0..<512).map { Float(($0 % 7) + 1) })
        let record512 = makeChunkRecord(
            notebookID: notebookID,
            sourceID: sourceID,
            headingPath: "Upgraded",
            text: "Nomic 512-d Matryoshka embeddings in disposable search cache.",
            embedding: vec512
        )
        try await index.wipeAndRebuild(
            embeddingModelID: "nomic-embed-text-v1.5-512d",
            dimension: 512,
            records: [record512]
        )
        #expect(await index.embeddingModelID == "nomic-embed-text-v1.5-512d")
        #expect(await index.embeddingDimension == 512)
        let hits512 = try await index.hybridSearch(
            HybridSearchQuery(notebookID: notebookID, queryText: "Matryoshka"),
            queryEmbedding: vec512
        )
        #expect(hits512.count == 1)
    }

    @Test("Hybrid Search Benchmark achieves <15 ms p95 on 2,000 realistic 384-d chunks on disk WAL DB")
    func hybridSearchLatencyBenchmark() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oln-search-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let index = try SQLiteSearchIndex(vaultRootURL: tempDir)
        let embedder = LocalAppleEmbedder()
        let notebookID = ULID.generate()
        let sourceIDs = (0..<10).map { _ in ULID.generate() }

        let topics = [
            ("Swift Concurrency > Actors", "Swift actors enforce data-race safety and reentrant await suspension points across executors."),
            ("SQLite > WAL Mode", "SQLite write-ahead logging enables concurrent readers alongside a single transactional writer using shared memory."),
            ("FSRS > Stability", "FSRS-6 spaced repetition computes difficulty, stability S, and power-law forgetting curve retrievability."),
            ("Networking > URLSession", "URLSession conditional GET uses ETag If-None-Match and If-Modified-Since for zero-cost 304 pings."),
            ("AppKit > TextKit 2", "TextKit 2 NSTextLayoutManager uses viewport-only fragment layout for sub-8ms keystroke latency on large markdown notes."),
            ("Retrieval > Hybrid RRF", "Reciprocal Rank Fusion combines SQLite FTS5 BM25 lexical rankings with Accelerate vDSP SIMD cosine similarity."),
            ("Anchors > W3C Selector", "W3C TextQuoteSelector stores exact quote with 64-character prefix and suffix context for fuzzy re-anchoring."),
            ("Graph > Prerequisite DAG", "Sugiyama layered topological layout arranges prerequisite edges left-to-right and isolates bottleneck concepts.")
        ]

        // Precompute topic embeddings once and synthesize 2,000 realistic chunk records
        let topicEmbeddings = try await embedder.embedBatch(topics.map { "\($0.0) \($0.1)" })
        var records: [IndexedChunkRecord] = []
        records.reserveCapacity(2_000)

        for i in 0..<2_000 {
            let topicIdx = i % topics.count
            let (heading, baseBody) = topics[topicIdx]
            var vec = topicEmbeddings[topicIdx]
            // Perturb slightly so every chunk has a distinct normalized 384-d embedding
            vec[i % 384] += Float((i % 13) + 1) * 0.015
            vec = VectorCodec.l2Normalize(vec)

            let tier: CorpusTrustTier = (i % 4 == 0) ? .pinnedAuthoritative : .supplementalReading
            let text = "\(baseBody) Passage variant #\(i) covering subsystem \(heading)."
            records.append(
                makeChunkRecord(
                    notebookID: notebookID,
                    sourceID: sourceIDs[i % sourceIDs.count],
                    trustTier: tier,
                    sourceTitle: "Reference Doc \(i % 10)",
                    headingPath: heading,
                    chunkIndex: i,
                    text: text,
                    embedding: vec
                )
            )
        }

        try await index.indexChunks(records)
        #expect(try await index.chunkCount(notebookID: notebookID) == 2_000)

        let queries = [
            "Swift actor reentrancy await suspension",
            "SQLite WAL concurrent readers transactional writer",
            "FSRS-6 stability forgetting curve retrievability",
            "URLSession ETag If-None-Match 304",
            "TextKit 2 viewport markdown layout latency"
        ]
        let queryEmbeddings = try await embedder.embedBatch(queries)

        // Warm up the notebook's contiguous SIMD cache once (normal steady-state active reading)
        _ = try await index.hybridSearch(
            HybridSearchQuery(notebookID: notebookID, queryText: queries[0], limit: 10),
            queryEmbedding: queryEmbeddings[0]
        )

        // Measure 25 steady-state hybrid queries
        var latenciesMs: [Double] = []
        latenciesMs.reserveCapacity(25)
        for iter in 0..<25 {
            let qIdx = iter % queries.count
            let start = ContinuousClock.now
            let hits = try await index.hybridSearch(
                HybridSearchQuery(notebookID: notebookID, queryText: queries[qIdx], limit: 10),
                queryEmbedding: queryEmbeddings[qIdx]
            )
            let elapsed = ContinuousClock.now - start
            let ms = Double(elapsed.components.seconds) * 1_000.0 + Double(elapsed.components.attoseconds) / 1e15
            latenciesMs.append(ms)
            #expect(hits.count == 10)
        }

        latenciesMs.sort()
        let p95Index = min(latenciesMs.count - 1, Int(Double(latenciesMs.count) * 0.95))
        let p95Ms = latenciesMs[p95Index]
        #expect(p95Ms < 15.0, "Hybrid RRF search p95 latency on 2,000 chunks was \(String(format: "%.2f", p95Ms)) ms (target <15 ms)")

        await index.close()
    }
}
