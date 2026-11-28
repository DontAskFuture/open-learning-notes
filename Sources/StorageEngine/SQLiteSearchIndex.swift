import Accelerate
import CoreModels
import Foundation
import SQLite3

/// SIMD vector serialization, scalar `int8` quantization, and L2 normalization helpers.
public enum VectorCodec {
    /// Returns an L2-normalized copy of `vector` using Apple `Accelerate`/`vDSP`.
    /// Returns a zero vector when the input norm is effectively zero.
    public static func l2Normalize(_ vector: [Float]) -> [Float] {
        guard !vector.isEmpty else { return [] }
        var sumSq: Float = 0
        vDSP_svesq(vector, 1, &sumSq, vDSP_Length(vector.count))
        guard sumSq > 1e-12 else {
            return [Float](repeating: 0, count: vector.count)
        }
        var norm = sqrt(sumSq)
        var out = [Float](repeating: 0, count: vector.count)
        vDSP_vsdiv(vector, 1, &norm, &out, 1, vDSP_Length(vector.count))
        return out
    }

    /// Computes exact dot product (cosine similarity for L2-normalized vectors) via `vDSP_dotpr`.
    public static func dotProduct(_ lhs: [Float], _ rhs: [Float]) -> Float {
        let count = min(lhs.count, rhs.count)
        guard count > 0 else { return 0 }
        var result: Float = 0
        vDSP_dotpr(lhs, 1, rhs, 1, &result, vDSP_Length(count))
        return result
    }

    /// Encodes a `[Float]` vector as raw contiguous little-endian `float32` bytes.
    public static func encodeFloat32(_ vector: [Float]) -> Data {
        guard !vector.isEmpty else { return Data() }
        var data = Data(count: vector.count * MemoryLayout<Float>.stride)
        data.withUnsafeMutableBytes { dst in
            let typedDst = dst.bindMemory(to: UInt32.self)
            for i in 0..<vector.count {
                typedDst[i] = vector[i].bitPattern.littleEndian
            }
        }
        return data
    }

    /// Decodes raw little-endian `float32` bytes into `[Float]`.
    public static func decodeFloat32(_ data: Data, expectedDimension: Int) throws -> [Float] {
        let expectedBytes = expectedDimension * MemoryLayout<Float>.stride
        guard data.count == expectedBytes else {
            throw StorageError.vectorDimensionMismatch(
                expected: expectedDimension,
                actual: data.count / MemoryLayout<Float>.stride
            )
        }
        var result = [Float](repeating: 0, count: expectedDimension)
        data.withUnsafeBytes { src in
            for i in 0..<expectedDimension {
                let raw = src.loadUnaligned(fromByteOffset: i * MemoryLayout<UInt32>.stride, as: UInt32.self)
                result[i] = Float(bitPattern: UInt32(littleEndian: raw))
            }
        }
        return result
    }

    /// Symmetric scalar `int8` quantization: 4-byte little-endian `Float` scale + `dim` `Int8` values.
    public static func quantizeInt8(_ vector: [Float]) -> Data {
        guard !vector.isEmpty else { return Data() }
        var maxAbs: Float = 0
        vDSP_maxmgv(vector, 1, &maxAbs, vDSP_Length(vector.count))
        let scale: Float = maxAbs > 1e-12 ? (maxAbs / 127.0) : 1.0
        let invScale: Float = 1.0 / scale

        var data = Data(count: 4 + vector.count)
        data.withUnsafeMutableBytes { raw in
            var scaleBits = scale.bitPattern.littleEndian
            withUnsafeBytes(of: &scaleBits) { src in
                raw.copyMemory(from: UnsafeRawBufferPointer(start: src.baseAddress, count: 4))
            }
            let base = raw.baseAddress!.advanced(by: 4).assumingMemoryBound(to: Int8.self)
            for i in 0..<vector.count {
                let scaled = (vector[i] * invScale).rounded()
                let clamped = max(-127.0, min(127.0, scaled))
                base[i] = Int8(clamped)
            }
        }
        return data
    }

    /// Dequantizes a symmetric scalar `int8` blob back into `[Float]`.
    public static func dequantizeInt8(_ data: Data, expectedDimension: Int) throws -> [Float] {
        let expectedBytes = 4 + expectedDimension
        guard data.count == expectedBytes else {
            throw StorageError.vectorDimensionMismatch(
                expected: expectedDimension,
                actual: max(0, data.count - 4)
            )
        }
        var result = [Float](repeating: 0, count: expectedDimension)
        data.withUnsafeBytes { raw in
            var scaleBits: UInt32 = 0
            withUnsafeMutableBytes(of: &scaleBits) { dst in
                dst.copyMemory(from: UnsafeRawBufferPointer(start: raw.baseAddress, count: 4))
            }
            let scale = Float(bitPattern: UInt32(littleEndian: scaleBits))
            let base = raw.baseAddress!.advanced(by: 4).assumingMemoryBound(to: Int8.self)
            for i in 0..<expectedDimension {
                result[i] = Float(base[i]) * scale
            }
        }
        return result
    }
}

/// Truly disposable hybrid retrieval index backed by `<vault>/.cache/search-index.sqlite`
/// (PRD §§3.4, 6.2 — Binding Reconciliation #1).
///
/// Combines:
/// - SQLite `FTS5` (`chunks_fts`, `porter unicode61` tokenizer) BM25 lexical ranking
/// - Apple `Accelerate`/`vDSP` SIMD matrix-vector cosine similarity scan over `int8`/`float32` vectors
/// - Reciprocal Rank Fusion (`k = 60`) with Tier 1 `pinned_authoritative` boost (`1.15x`)
/// - Live `allowedSourceIDs` and `includeUserNotes` filtering
/// - Disposable `NotebookCentroidCache` and `ConceptEmbeddingCache` keyed by `embedding_model_id`
public actor SQLiteSearchIndex: SearchIndexProtocol {
    public static let currentSchemaVersion: Int = 1
    public static let maxChunkTokens: Int = 400

    private struct NotebookVectorCache {
        var chunkIDs: [ULID]
        var indexByChunkID: [ULID: Int]
        var sourceIDs: [ULID]
        var trustTiers: [CorpusTrustTier]
        /// Contiguous `chunkIDs.count * dimension` L2-normalized Float32 row-major matrix.
        var matrix: [Float]
    }

    public let databasePath: String
    private var connection: SQLiteConnection
    private var currentEmbeddingModelID: String
    private var currentEmbeddingDimension: Int
    private var notebookVectorCaches: [ULID: NotebookVectorCache] = [:]

    private static let stopWords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "but", "by", "do", "does",
        "for", "from", "had", "has", "have", "how", "in", "into", "is", "it",
        "its", "of", "on", "or", "that", "the", "their", "this", "to", "was",
        "were", "what", "when", "where", "which", "who", "why", "with"
    ]

    /// Opens or creates `<vaultRootURL>/.cache/search-index.sqlite`.
    public init(
        vaultRootURL: URL,
        embeddingModelID: String = LocalAppleEmbedder.defaultModelID,
        embeddingDimension: Int = LocalAppleEmbedder.defaultDimension
    ) throws {
        let dbURL = vaultRootURL
            .appendingPathComponent(".cache", isDirectory: true)
            .appendingPathComponent("search-index.sqlite", isDirectory: false)
        try self.init(
            databaseURL: dbURL,
            embeddingModelID: embeddingModelID,
            embeddingDimension: embeddingDimension
        )
    }

    /// Opens or creates a disposable search index at `databaseURL`.
    public init(
        databaseURL: URL,
        embeddingModelID: String = LocalAppleEmbedder.defaultModelID,
        embeddingDimension: Int = LocalAppleEmbedder.defaultDimension
    ) throws {
        let conn = try SQLiteConnection(path: databaseURL.path, configuration: .searchCacheDefault)
        try self.init(
            connection: conn,
            embeddingModelID: embeddingModelID,
            embeddingDimension: embeddingDimension
        )
    }

    /// Creates an in-memory `SQLiteSearchIndex` for unit tests and benchmarks.
    public init(
        inMemory: Bool = true,
        embeddingModelID: String = LocalAppleEmbedder.defaultModelID,
        embeddingDimension: Int = LocalAppleEmbedder.defaultDimension
    ) throws {
        precondition(inMemory, "Use init(databaseURL:) or init(vaultRootURL:) for on-disk indexes")
        let conn = try SQLiteConnection(path: ":memory:", configuration: .searchCacheDefault)
        try self.init(
            connection: conn,
            embeddingModelID: embeddingModelID,
            embeddingDimension: embeddingDimension
        )
    }

    public init(
        connection: SQLiteConnection,
        embeddingModelID: String = LocalAppleEmbedder.defaultModelID,
        embeddingDimension: Int = LocalAppleEmbedder.defaultDimension
    ) throws {
        self.databasePath = connection.path
        self.connection = connection
        self.currentEmbeddingModelID = embeddingModelID
        self.currentEmbeddingDimension = embeddingDimension

        try Self.migrateIfNeeded(
            connection: connection,
            defaultModelID: embeddingModelID,
            defaultDimension: embeddingDimension
        )

        if let storedModel = try connection.scalarString(
            "SELECT value FROM index_meta WHERE key = 'embedding_model_id';"
        ) {
            self.currentEmbeddingModelID = storedModel
        }
        if let storedDimStr = try connection.scalarString(
            "SELECT value FROM index_meta WHERE key = 'embedding_dimension';"
        ), let storedDim = Int(storedDimStr) {
            self.currentEmbeddingDimension = storedDim
        }
    }

    // MARK: - SearchIndexProtocol Properties

    public var embeddingModelID: String {
        currentEmbeddingModelID
    }

    public var embeddingDimension: Int {
        currentEmbeddingDimension
    }

    // MARK: - Chunk Indexing & Targeted Replacement

    public func indexChunks(_ records: [IndexedChunkRecord]) async throws {
        guard !records.isEmpty else { return }
        try validateRecords(records)

        var affectedNotebooks: Set<ULID> = []
        try connection.inTransaction { conn in
            for record in records {
                try upsertChunkRecord(record, on: conn)
                affectedNotebooks.insert(record.chunk.notebookID)
            }
        }
        for notebookID in affectedNotebooks {
            notebookVectorCaches.removeValue(forKey: notebookID)
        }
    }

    public func deleteChunks(snapshotID: ULID, headingPaths: [String]?) async throws {
        var affectedNotebooks: Set<ULID> = []
        try connection.inTransaction { conn in
            if let headingPaths {
                guard !headingPaths.isEmpty else { return }
                let placeholders = Array(repeating: "?", count: headingPaths.count).joined(separator: ", ")
                let bindings: [SQLiteValue] = [.ulid(snapshotID)] + headingPaths.map { .text($0) }

                let nbRows = try conn.query(
                    "SELECT DISTINCT notebook_id FROM source_chunks WHERE snapshot_id = ? AND heading_path IN (\(placeholders));",
                    bindings: bindings
                )
                for row in nbRows {
                    affectedNotebooks.insert(try row.ulid("notebook_id"))
                }

                try conn.run(
                    """
                    DELETE FROM chunks_fts
                    WHERE chunk_id IN (
                        SELECT id FROM source_chunks
                        WHERE snapshot_id = ? AND heading_path IN (\(placeholders))
                    );
                    """,
                    bindings: bindings
                )
                try conn.run(
                    "DELETE FROM source_chunks WHERE snapshot_id = ? AND heading_path IN (\(placeholders));",
                    bindings: bindings
                )
            } else {
                let nbRows = try conn.query(
                    "SELECT DISTINCT notebook_id FROM source_chunks WHERE snapshot_id = ?;",
                    bindings: [.ulid(snapshotID)]
                )
                for row in nbRows {
                    affectedNotebooks.insert(try row.ulid("notebook_id"))
                }

                try conn.run(
                    "DELETE FROM chunks_fts WHERE chunk_id IN (SELECT id FROM source_chunks WHERE snapshot_id = ?);",
                    bindings: [.ulid(snapshotID)]
                )
                try conn.run(
                    "DELETE FROM source_chunks WHERE snapshot_id = ?;",
                    bindings: [.ulid(snapshotID)]
                )
            }
        }
        for notebookID in affectedNotebooks {
            notebookVectorCaches.removeValue(forKey: notebookID)
        }
    }

    public func deleteChunks(sourceID: ULID) async throws {
        var affectedNotebooks: Set<ULID> = []
        try connection.inTransaction { conn in
            let nbRows = try conn.query(
                "SELECT DISTINCT notebook_id FROM source_chunks WHERE source_id = ?;",
                bindings: [.ulid(sourceID)]
            )
            for row in nbRows {
                affectedNotebooks.insert(try row.ulid("notebook_id"))
            }

            try conn.run(
                "DELETE FROM chunks_fts WHERE source_id = ?;",
                bindings: [.ulid(sourceID)]
            )
            try conn.run(
                "DELETE FROM source_chunks WHERE source_id = ?;",
                bindings: [.ulid(sourceID)]
            )
        }
        for notebookID in affectedNotebooks {
            notebookVectorCaches.removeValue(forKey: notebookID)
        }
    }

    /// Atomically replaces chunks for targeted `headingPaths` of a snapshot (PRD FR-2.3).
    public func replaceChunks(
        forSnapshotID snapshotID: ULID,
        headingPaths: [String],
        chunks: [IndexedChunkRecord]
    ) async throws {
        try validateRecords(chunks)

        var affectedNotebooks: Set<ULID> = []
        try connection.inTransaction { conn in
            if !headingPaths.isEmpty {
                let placeholders = Array(repeating: "?", count: headingPaths.count).joined(separator: ", ")
                let bindings: [SQLiteValue] = [.ulid(snapshotID)] + headingPaths.map { .text($0) }

                let nbRows = try conn.query(
                    "SELECT DISTINCT notebook_id FROM source_chunks WHERE snapshot_id = ? AND heading_path IN (\(placeholders));",
                    bindings: bindings
                )
                for row in nbRows {
                    affectedNotebooks.insert(try row.ulid("notebook_id"))
                }

                try conn.run(
                    """
                    DELETE FROM chunks_fts
                    WHERE chunk_id IN (
                        SELECT id FROM source_chunks
                        WHERE snapshot_id = ? AND heading_path IN (\(placeholders))
                    );
                    """,
                    bindings: bindings
                )
                try conn.run(
                    "DELETE FROM source_chunks WHERE snapshot_id = ? AND heading_path IN (\(placeholders));",
                    bindings: bindings
                )
            }

            for record in chunks {
                try upsertChunkRecord(record, on: conn)
                affectedNotebooks.insert(record.chunk.notebookID)
            }
        }

        for notebookID in affectedNotebooks {
            notebookVectorCaches.removeValue(forKey: notebookID)
        }
    }

    /// Returns the total count of indexed chunks for a notebook (or across all notebooks when `nil`).
    public func chunkCount(notebookID: ULID? = nil) throws -> Int {
        if let notebookID {
            return Int(try connection.scalarInt64(
                "SELECT COUNT(*) FROM source_chunks WHERE notebook_id = ?;",
                bindings: [.ulid(notebookID)]
            ) ?? 0)
        }
        return Int(try connection.scalarInt64("SELECT COUNT(*) FROM source_chunks;") ?? 0)
    }

    // MARK: - Hybrid Search (FTS5 BM25 + Accelerate vDSP SIMD + RRF k=60 + Tier 1 Boost)

    public func hybridSearch(
        _ query: HybridSearchQuery,
        queryEmbedding: [Float]?
    ) async throws -> [HybridSearchHit] {
        guard query.limit > 0 else { return [] }

        var effectiveTiers = query.allowedTrustTiers
        if query.includeUserNotes {
            effectiveTiers.insert(.userNote)
        } else {
            effectiveTiers.remove(.userNote)
        }
        guard !effectiveTiers.isEmpty else { return [] }

        if let allowedSourceIDs = query.allowedSourceIDs, allowedSourceIDs.isEmpty {
            return []
        }

        let candidatePoolLimit = max(query.limit * 5, 100)

        // 1. Lexical FTS5 BM25 branch
        let ftsRanked = try runFTS5Search(
            notebookID: query.notebookID,
            queryText: query.queryText,
            effectiveTiers: effectiveTiers,
            allowedSourceIDs: query.allowedSourceIDs,
            limit: candidatePoolLimit
        )

        // 2. Dense SIMD Cosine branch (Accelerate/vDSP)
        let vectorRanked: [(chunkID: ULID, similarity: Double)]
        if let queryEmbedding {
            guard queryEmbedding.count == currentEmbeddingDimension else {
                throw StorageError.vectorDimensionMismatch(
                    expected: currentEmbeddingDimension,
                    actual: queryEmbedding.count
                )
            }
            vectorRanked = try runSIMDVectorSearch(
                notebookID: query.notebookID,
                queryEmbedding: queryEmbedding,
                effectiveTiers: effectiveTiers,
                allowedSourceIDs: query.allowedSourceIDs,
                limit: candidatePoolLimit
            )
        } else {
            vectorRanked = []
        }

        guard !ftsRanked.isEmpty || !vectorRanked.isEmpty else {
            return []
        }

        // 3. Reciprocal Rank Fusion (k = query.rrfK, default 60.0)
        let rrfK = query.rrfK > 0 ? query.rrfK : 60.0
        var ftsRankByID: [ULID: (rank: Int, bm25: Double)] = [:]
        ftsRankByID.reserveCapacity(ftsRanked.count)
        for (idx, item) in ftsRanked.enumerated() {
            ftsRankByID[item.chunkID] = (idx + 1, item.bm25Score)
        }

        var vecRankByID: [ULID: (rank: Int, similarity: Double)] = [:]
        vecRankByID.reserveCapacity(vectorRanked.count)
        for (idx, item) in vectorRanked.enumerated() {
            vecRankByID[item.chunkID] = (idx + 1, item.similarity)
        }

        var allCandidateIDs: Set<ULID> = []
        allCandidateIDs.reserveCapacity(ftsRankByID.count + vecRankByID.count)
        for id in ftsRankByID.keys { allCandidateIDs.insert(id) }
        for id in vecRankByID.keys { allCandidateIDs.insert(id) }

        // Look up trust tiers in O(candidateCount) from in-memory cache if loaded, else SQLite
        let tierByID: [ULID: CorpusTrustTier]
        if let cache = notebookVectorCaches[query.notebookID] {
            var map: [ULID: CorpusTrustTier] = [:]
            map.reserveCapacity(allCandidateIDs.count)
            for cid in allCandidateIDs {
                if let idx = cache.indexByChunkID[cid] {
                    map[cid] = cache.trustTiers[idx]
                }
            }
            tierByID = map
        } else {
            tierByID = try fetchTrustTiers(for: Array(allCandidateIDs))
        }

        struct ScoredCandidate {
            let chunkID: ULID
            let rrfScore: Double
            let bm25Score: Double?
            let vectorSimilarity: Double?
        }

        var scored: [ScoredCandidate] = []
        scored.reserveCapacity(allCandidateIDs.count)

        for chunkID in allCandidateIDs {
            let ftsInfo = ftsRankByID[chunkID]
            let vecInfo = vecRankByID[chunkID]
            let ftsTerm = ftsInfo.map { 1.0 / (rrfK + Double($0.rank)) } ?? 0.0
            let vecTerm = vecInfo.map { 1.0 / (rrfK + Double($0.rank)) } ?? 0.0
            let trustTier = tierByID[chunkID] ?? .supplementalReading
            let boostedRRF = (ftsTerm + vecTerm) * trustTier.defaultRetrievalBoost

            scored.append(
                ScoredCandidate(
                    chunkID: chunkID,
                    rrfScore: boostedRRF,
                    bm25Score: ftsInfo?.bm25,
                    vectorSimilarity: vecInfo?.similarity
                )
            )
        }

        scored.sort { lhs, rhs in
            if abs(lhs.rrfScore - rhs.rrfScore) > 1e-12 {
                return lhs.rrfScore > rhs.rrfScore
            }
            let lVec = lhs.vectorSimilarity ?? -Double.infinity
            let rVec = rhs.vectorSimilarity ?? -Double.infinity
            if abs(lVec - rVec) > 1e-12 {
                return lVec > rVec
            }
            let lBM25 = lhs.bm25Score ?? -Double.infinity
            let rBM25 = rhs.bm25Score ?? -Double.infinity
            if abs(lBM25 - rBM25) > 1e-12 {
                return lBM25 > rBM25
            }
            return lhs.chunkID < rhs.chunkID
        }

        let topScored = Array(scored.prefix(query.limit))
        let topIDs = topScored.map(\.chunkID)
        let hydratedByID = try fetchChunkRows(ids: topIDs)
        let highlightTokens = Self.extractSearchTokens(from: query.queryText)

        var hits: [HybridSearchHit] = []
        hits.reserveCapacity(topScored.count)
        for item in topScored {
            guard let row = hydratedByID[item.chunkID] else { continue }
            let fullText = try row.string("text")
            let snippet = Self.makeSnippet(from: fullText, matching: highlightTokens, maxLength: 240)
            hits.append(
                HybridSearchHit(
                    chunkID: item.chunkID,
                    sourceID: try row.ulid("source_id"),
                    snapshotID: try row.ulid("snapshot_id"),
                    notebookID: try row.ulid("notebook_id"),
                    trustTier: try row.rawEnum("trust_tier", as: CorpusTrustTier.self),
                    sourceTitle: try row.string("source_title"),
                    headingPath: try row.string("heading_path"),
                    charStart: try row.int("char_start"),
                    charEnd: try row.int("char_end"),
                    pageNumber: try row.optionalInt("page_number"),
                    snippet: snippet,
                    fullChunkText: fullText,
                    bm25Score: item.bm25Score,
                    vectorSimilarity: item.vectorSimilarity,
                    rrfScore: item.rrfScore
                )
            )
        }
        return hits
    }

    // MARK: - Notebook Centroid & Concept Embedding Caches

    public func updateNotebookCentroid(
        notebookID: ULID,
        centroid: [Float],
        modelID: String
    ) async throws {
        guard !centroid.isEmpty else {
            throw StorageError.vectorDimensionMismatch(expected: currentEmbeddingDimension, actual: 0)
        }
        let normalized = VectorCodec.l2Normalize(centroid)
        let blob = VectorCodec.encodeFloat32(normalized)
        try connection.run(
            """
            INSERT INTO notebook_centroid_cache (notebook_id, embedding_model_id, centroid_vec_blob, updated_at)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(notebook_id, embedding_model_id) DO UPDATE SET
                centroid_vec_blob = excluded.centroid_vec_blob,
                updated_at = excluded.updated_at;
            """,
            bindings: [.ulid(notebookID), .text(modelID), .blob(blob), .date(Date())]
        )
    }

    public func fetchNotebookCentroid(
        notebookID: ULID,
        modelID: String
    ) async throws -> [Float]? {
        guard let row = try connection.queryOne(
            """
            SELECT centroid_vec_blob FROM notebook_centroid_cache
            WHERE notebook_id = ? AND embedding_model_id = ?;
            """,
            bindings: [.ulid(notebookID), .text(modelID)]
        ) else {
            return nil
        }
        let blob = try row.data("centroid_vec_blob")
        let dim = blob.count / MemoryLayout<Float>.stride
        return try VectorCodec.decodeFloat32(blob, expectedDimension: dim)
    }

    public func upsertConceptEmbedding(
        conceptID: ULID,
        notebookID: ULID,
        embedding: [Float],
        modelID: String
    ) async throws {
        guard !embedding.isEmpty else {
            throw StorageError.vectorDimensionMismatch(expected: currentEmbeddingDimension, actual: 0)
        }
        let normalized = VectorCodec.l2Normalize(embedding)
        let int8Blob = VectorCodec.quantizeInt8(normalized)
        let f32Blob = VectorCodec.encodeFloat32(normalized)
        try connection.run(
            """
            INSERT INTO concept_embedding_cache (
                concept_id, notebook_id, embedding_model_id, vec_int8_blob, vec_f32_blob, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(concept_id, embedding_model_id) DO UPDATE SET
                notebook_id = excluded.notebook_id,
                vec_int8_blob = excluded.vec_int8_blob,
                vec_f32_blob = excluded.vec_f32_blob,
                updated_at = excluded.updated_at;
            """,
            bindings: [
                .ulid(conceptID),
                .ulid(notebookID),
                .text(modelID),
                .blob(int8Blob),
                .blob(f32Blob),
                .date(Date())
            ]
        )
    }

    public func fetchConceptEmbeddings(
        notebookID: ULID,
        modelID: String
    ) async throws -> [ULID: [Float]] {
        let rows = try connection.query(
            """
            SELECT concept_id, vec_f32_blob, vec_int8_blob
            FROM concept_embedding_cache
            WHERE notebook_id = ? AND embedding_model_id = ?;
            """,
            bindings: [.ulid(notebookID), .text(modelID)]
        )
        var result: [ULID: [Float]] = [:]
        result.reserveCapacity(rows.count)
        for row in rows {
            let conceptID = try row.ulid("concept_id")
            if let f32Blob = try row.optionalData("vec_f32_blob"), !f32Blob.isEmpty {
                let dim = f32Blob.count / MemoryLayout<Float>.stride
                result[conceptID] = try VectorCodec.decodeFloat32(f32Blob, expectedDimension: dim)
            } else {
                let int8Blob = try row.data("vec_int8_blob")
                let dim = max(0, int8Blob.count - 4)
                result[conceptID] = try VectorCodec.dequantizeInt8(int8Blob, expectedDimension: dim)
            }
        }
        return result
    }

    // MARK: - Reset, Wipe & Rebuild, Memory Lifecycle

    public func resetIndex(embeddingModelID: String, dimension: Int) async throws {
        guard dimension > 0 else {
            throw StorageError.vectorDimensionMismatch(expected: 1, actual: dimension)
        }

        notebookVectorCaches.removeAll(keepingCapacity: false)

        try connection.inTransaction { conn in
            try conn.execute(
                """
                DELETE FROM chunks_fts;
                DELETE FROM source_chunks;
                DELETE FROM notebook_centroid_cache;
                DELETE FROM concept_embedding_cache;
                """
            )
            try conn.run(
                "INSERT OR REPLACE INTO index_meta (key, value) VALUES ('embedding_model_id', ?);",
                bindings: [.text(embeddingModelID)]
            )
            try conn.run(
                "INSERT OR REPLACE INTO index_meta (key, value) VALUES ('embedding_dimension', ?);",
                bindings: [.text(String(dimension))]
            )
        }

        currentEmbeddingModelID = embeddingModelID
        currentEmbeddingDimension = dimension
    }

    /// Completely wipes the disposable `.cache/search-index.sqlite` file (or tables if in-memory),
    /// reinitializes it for `(embeddingModelID, dimension)`, and deterministically indexes `records`.
    public func wipeAndRebuild(
        embeddingModelID: String,
        dimension: Int,
        records: [IndexedChunkRecord]
    ) async throws {
        guard dimension > 0 else {
            throw StorageError.vectorDimensionMismatch(expected: 1, actual: dimension)
        }

        notebookVectorCaches.removeAll(keepingCapacity: false)

        if !connection.isInMemory {
            connection.close()
            let fm = FileManager.default
            for suffix in ["", "-wal", "-shm"] {
                let targetPath = databasePath + suffix
                if fm.fileExists(atPath: targetPath) {
                    try fm.removeItem(atPath: targetPath)
                }
            }
            let reopened = try SQLiteConnection(path: databasePath, configuration: .searchCacheDefault)
            try Self.migrateIfNeeded(
                connection: reopened,
                defaultModelID: embeddingModelID,
                defaultDimension: dimension
            )
            connection = reopened
            currentEmbeddingModelID = embeddingModelID
            currentEmbeddingDimension = dimension
        } else {
            try await resetIndex(embeddingModelID: embeddingModelID, dimension: dimension)
        }

        if !records.isEmpty {
            try await indexChunks(records)
        }
    }

    public func shrinkMemory() async {
        notebookVectorCaches.removeAll(keepingCapacity: false)
        connection.shrinkMemory()
    }

    public func close() {
        notebookVectorCaches.removeAll(keepingCapacity: false)
        connection.close()
    }

    public func tableNames() throws -> Set<String> {
        try connection.tableNames()
    }

    // MARK: - Private Search & Cache Implementation

    private func validateRecords(_ records: [IndexedChunkRecord]) throws {
        for record in records {
            if record.chunk.tokenCount < 0 || record.chunk.tokenCount > Self.maxChunkTokens {
                throw StorageError.constraintViolation(
                    message: "SourceChunk \(record.chunk.id.canonicalString) tokenCount \(record.chunk.tokenCount) exceeds cap of \(Self.maxChunkTokens) tokens"
                )
            }
            if record.embedding.count != currentEmbeddingDimension {
                throw StorageError.vectorDimensionMismatch(
                    expected: currentEmbeddingDimension,
                    actual: record.embedding.count
                )
            }
        }
    }

    private func upsertChunkRecord(_ record: IndexedChunkRecord, on conn: SQLiteConnection) throws {
        let chunk = record.chunk
        let normalized = VectorCodec.l2Normalize(record.embedding)
        let int8Blob = VectorCodec.quantizeInt8(normalized)
        let f32Blob = VectorCodec.encodeFloat32(normalized)
        let modelID = chunk.embeddingModelID ?? currentEmbeddingModelID

        try conn.run("DELETE FROM chunks_fts WHERE chunk_id = ?;", bindings: [.ulid(chunk.id)])

        let sql = """
        INSERT INTO source_chunks (
            id, snapshot_id, source_id, notebook_id, trust_tier, source_title,
            heading_path, chunk_index, char_start, char_end, page_number,
            text, text_sha256, token_count, embedding_model_id,
            vec_int8_blob, vec_f32_blob
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            snapshot_id = excluded.snapshot_id,
            source_id = excluded.source_id,
            notebook_id = excluded.notebook_id,
            trust_tier = excluded.trust_tier,
            source_title = excluded.source_title,
            heading_path = excluded.heading_path,
            chunk_index = excluded.chunk_index,
            char_start = excluded.char_start,
            char_end = excluded.char_end,
            page_number = excluded.page_number,
            text = excluded.text,
            text_sha256 = excluded.text_sha256,
            token_count = excluded.token_count,
            embedding_model_id = excluded.embedding_model_id,
            vec_int8_blob = excluded.vec_int8_blob,
            vec_f32_blob = excluded.vec_f32_blob;
        """
        try conn.run(sql, bindings: [
            .ulid(chunk.id),
            .ulid(chunk.snapshotID),
            .ulid(chunk.sourceID),
            .ulid(chunk.notebookID),
            .text(chunk.trustTier.rawValue),
            .text(record.sourceTitle),
            .text(chunk.headingPath),
            .int(chunk.chunkIndex),
            .int(chunk.charStart),
            .int(chunk.charEnd),
            .int(chunk.pageNumber),
            .text(chunk.text),
            .text(chunk.textSHA256),
            .int(chunk.tokenCount),
            .text(modelID),
            .blob(int8Blob),
            .blob(f32Blob)
        ])

        try conn.run(
            """
            INSERT INTO chunks_fts (
                chunk_id, notebook_id, source_id, trust_tier, source_title, heading_path, body
            ) VALUES (?, ?, ?, ?, ?, ?, ?);
            """,
            bindings: [
                .ulid(chunk.id),
                .ulid(chunk.notebookID),
                .ulid(chunk.sourceID),
                .text(chunk.trustTier.rawValue),
                .text(record.sourceTitle),
                .text(chunk.headingPath),
                .text(chunk.text)
            ]
        )
    }

    private func runFTS5Search(
        notebookID: ULID,
        queryText: String,
        effectiveTiers: Set<CorpusTrustTier>,
        allowedSourceIDs: Set<ULID>?,
        limit: Int
    ) throws -> [(chunkID: ULID, bm25Score: Double)] {
        guard let ftsQuery = Self.buildFTS5Query(from: queryText) else {
            return []
        }

        let sortedTiers = effectiveTiers.map(\.rawValue).sorted()
        let tierPlaceholders = Array(repeating: "?", count: sortedTiers.count).joined(separator: ", ")

        var sql = """
        SELECT chunk_id, bm25(chunks_fts, 0.0, 0.0, 0.0, 0.0, 1.5, 2.0, 1.0) AS rank
        FROM chunks_fts
        WHERE chunks_fts MATCH ?
          AND notebook_id = ?
          AND trust_tier IN (\(tierPlaceholders))
        """
        var bindings: [SQLiteValue] = [.text(ftsQuery), .ulid(notebookID)]
        bindings.append(contentsOf: sortedTiers.map { .text($0) })

        if let allowedSourceIDs {
            let sortedSources = allowedSourceIDs.sorted()
            let srcPlaceholders = Array(repeating: "?", count: sortedSources.count).joined(separator: ", ")
            sql += " AND source_id IN (\(srcPlaceholders))"
            bindings.append(contentsOf: sortedSources.map { .ulid($0) })
        }

        sql += " ORDER BY rank ASC LIMIT ?;"
        bindings.append(.int(limit))

        let rows = try connection.query(sql, bindings: bindings)
        var results: [(chunkID: ULID, bm25Score: Double)] = []
        results.reserveCapacity(rows.count)
        for row in rows {
            let id = try row.ulid("chunk_id")
            let rawBM25 = try row.double("rank")
            // FTS5 bm25() returns negative scores where more negative is a stronger match.
            results.append((chunkID: id, bm25Score: -rawBM25))
        }
        return results
    }

    private func loadOrGetVectorCache(notebookID: ULID) throws -> NotebookVectorCache {
        if let existing = notebookVectorCaches[notebookID] {
            return existing
        }

        let dim = currentEmbeddingDimension
        let expectedF32Bytes = dim * MemoryLayout<Float>.stride
        var chunkIDs: [ULID] = []
        var sourceIDs: [ULID] = []
        var trustTiers: [CorpusTrustTier] = []
        var matrix: [Float] = []

        try connection.queryRaw(
            """
            SELECT id, source_id, trust_tier, vec_f32_blob, vec_int8_blob
            FROM source_chunks
            WHERE notebook_id = ?;
            """,
            bindings: [.ulid(notebookID)]
        ) { stmt in
            guard
                let idPtr = sqlite3_column_text(stmt, 0),
                let srcPtr = sqlite3_column_text(stmt, 1),
                let tierPtr = sqlite3_column_text(stmt, 2)
            else { return }

            guard
                let chunkID = ULID(String(cString: idPtr)),
                let sourceID = ULID(String(cString: srcPtr)),
                let tier = CorpusTrustTier(rawValue: String(cString: tierPtr))
            else { return }

            let f32Bytes = Int(sqlite3_column_bytes(stmt, 3))
            if f32Bytes == expectedF32Bytes, let blobPtr = sqlite3_column_blob(stmt, 3) {
                let startOffset = matrix.count
                matrix.append(contentsOf: repeatElement(Float(0), count: dim))
                let rawBuf = UnsafeRawBufferPointer(start: blobPtr, count: f32Bytes)
                matrix.withUnsafeMutableBufferPointer { dst in
                    for i in 0..<dim {
                        let bits = rawBuf.loadUnaligned(fromByteOffset: i * MemoryLayout<UInt32>.stride, as: UInt32.self)
                        dst[startOffset + i] = Float(bitPattern: UInt32(littleEndian: bits))
                    }
                }
                chunkIDs.append(chunkID)
                sourceIDs.append(sourceID)
                trustTiers.append(tier)
            } else {
                let int8Bytes = Int(sqlite3_column_bytes(stmt, 4))
                if int8Bytes == 4 + dim, let blobPtr = sqlite3_column_blob(stmt, 4) {
                    let data = Data(bytes: blobPtr, count: int8Bytes)
                    if let dequantized = try? VectorCodec.dequantizeInt8(data, expectedDimension: dim) {
                        matrix.append(contentsOf: VectorCodec.l2Normalize(dequantized))
                        chunkIDs.append(chunkID)
                        sourceIDs.append(sourceID)
                        trustTiers.append(tier)
                    }
                }
            }
        }

        var indexByChunkID: [ULID: Int] = [:]
        indexByChunkID.reserveCapacity(chunkIDs.count)
        for (idx, cid) in chunkIDs.enumerated() {
            indexByChunkID[cid] = idx
        }

        let cache = NotebookVectorCache(
            chunkIDs: chunkIDs,
            indexByChunkID: indexByChunkID,
            sourceIDs: sourceIDs,
            trustTiers: trustTiers,
            matrix: matrix
        )
        notebookVectorCaches[notebookID] = cache
        return cache
    }

    private func runSIMDVectorSearch(
        notebookID: ULID,
        queryEmbedding: [Float],
        effectiveTiers: Set<CorpusTrustTier>,
        allowedSourceIDs: Set<ULID>?,
        limit: Int
    ) throws -> [(chunkID: ULID, similarity: Double)] {
        let normalizedQuery = VectorCodec.l2Normalize(queryEmbedding)
        var queryNormSq: Float = 0
        vDSP_svesq(normalizedQuery, 1, &queryNormSq, vDSP_Length(normalizedQuery.count))
        guard queryNormSq > 1e-12 else { return [] }

        let cache = try loadOrGetVectorCache(notebookID: notebookID)
        let rowCount = cache.chunkIDs.count
        guard rowCount > 0 else { return [] }

        let dim = currentEmbeddingDimension
        var scores = [Float](repeating: 0, count: rowCount)

        // Single Accelerate/vDSP matrix-vector product: scores[rowCount x 1] = matrix[rowCount x dim] * q[dim x 1]
        vDSP_mmul(
            cache.matrix,
            1,
            normalizedQuery,
            1,
            &scores,
            1,
            vDSP_Length(rowCount),
            1,
            vDSP_Length(dim)
        )

        // Maintain a bounded min-heap of size `limit` for O(N) threshold-rejected top-K selection
        var heap: [(index: Int, score: Float)] = []
        heap.reserveCapacity(min(rowCount, limit) + 1)

        @inline(__always)
        func siftUp(_ startIdx: Int) {
            var child = startIdx
            while child > 0 {
                let parent = (child - 1) >> 1
                if heap[child].score < heap[parent].score {
                    heap.swapAt(child, parent)
                    child = parent
                } else {
                    break
                }
            }
        }

        @inline(__always)
        func siftDown(_ startIdx: Int) {
            var parent = startIdx
            let count = heap.count
            while true {
                let left = (parent << 1) + 1
                if left >= count { break }
                let right = left + 1
                var smallest = left
                if right < count && heap[right].score < heap[left].score {
                    smallest = right
                }
                if heap[smallest].score < heap[parent].score {
                    heap.swapAt(smallest, parent)
                    parent = smallest
                } else {
                    break
                }
            }
        }

        @inline(__always)
        func consider(_ index: Int, _ score: Float) {
            if heap.count < limit {
                heap.append((index, score))
                siftUp(heap.count - 1)
            } else if score > heap[0].score {
                heap[0] = (index, score)
                siftDown(0)
            }
        }

        if let allowedSourceIDs {
            for i in 0..<rowCount {
                if effectiveTiers.contains(cache.trustTiers[i]) && allowedSourceIDs.contains(cache.sourceIDs[i]) {
                    consider(i, scores[i])
                }
            }
        } else {
            for i in 0..<rowCount {
                if effectiveTiers.contains(cache.trustTiers[i]) {
                    consider(i, scores[i])
                }
            }
        }

        guard !heap.isEmpty else { return [] }

        heap.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return cache.chunkIDs[lhs.index] < cache.chunkIDs[rhs.index]
        }

        var results: [(chunkID: ULID, similarity: Double)] = []
        results.reserveCapacity(heap.count)
        for entry in heap {
            results.append((chunkID: cache.chunkIDs[entry.index], similarity: Double(entry.score)))
        }
        return results
    }

    private func fetchTrustTiers(for ids: [ULID]) throws -> [ULID: CorpusTrustTier] {
        guard !ids.isEmpty else { return [:] }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ", ")
        let rows = try connection.query(
            "SELECT id, trust_tier FROM source_chunks WHERE id IN (\(placeholders));",
            bindings: ids.map { .ulid($0) }
        )
        var map: [ULID: CorpusTrustTier] = [:]
        map.reserveCapacity(rows.count)
        for row in rows {
            map[try row.ulid("id")] = try row.rawEnum("trust_tier", as: CorpusTrustTier.self)
        }
        return map
    }

    private func fetchChunkRows(ids: [ULID]) throws -> [ULID: SQLiteRow] {
        guard !ids.isEmpty else { return [:] }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ", ")
        let rows = try connection.query(
            """
            SELECT id, snapshot_id, source_id, notebook_id, trust_tier,
                   source_title, heading_path, char_start, char_end, page_number, text
            FROM source_chunks
            WHERE id IN (\(placeholders));
            """,
            bindings: ids.map { .ulid($0) }
        )
        var map: [ULID: SQLiteRow] = [:]
        map.reserveCapacity(rows.count)
        for row in rows {
            map[try row.ulid("id")] = row
        }
        return map
    }

    private static func extractSearchTokens(from text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        for scalar in text.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "_" {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                tokens.append(current.lowercased())
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            tokens.append(current.lowercased())
        }
        return tokens
    }

    private static func buildFTS5Query(from queryText: String) -> String? {
        let allTokens = extractSearchTokens(from: queryText)
        guard !allTokens.isEmpty else { return nil }

        let contentTokens = allTokens.filter { !stopWords.contains($0) }
        let chosen = contentTokens.isEmpty ? allTokens : contentTokens

        var seen: Set<String> = []
        var uniqueTokens: [String] = []
        for token in chosen where seen.insert(token).inserted {
            uniqueTokens.append(token)
        }

        let escaped = uniqueTokens.map { token -> String in
            let safe = token.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(safe)\""
        }
        return escaped.joined(separator: " OR ")
    }

    private static func makeSnippet(from text: String, matching tokens: [String], maxLength: Int) -> String {
        let cleaned = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count > maxLength else { return cleaned }

        let lowered = cleaned.lowercased()
        var bestRange: Range<String.Index>?
        for token in tokens where token.count >= 2 && !stopWords.contains(token) {
            if let range = lowered.range(of: token) {
                bestRange = range
                break
            }
        }

        if let match = bestRange {
            let matchOffset = lowered.distance(from: lowered.startIndex, to: match.lowerBound)
            let startOffset = max(0, matchOffset - maxLength / 3)
            let endOffset = min(cleaned.count, startOffset + maxLength)
            let startIdx = cleaned.index(cleaned.startIndex, offsetBy: startOffset)
            let endIdx = cleaned.index(cleaned.startIndex, offsetBy: endOffset)
            let prefix = startOffset > 0 ? "..." : ""
            let suffix = endOffset < cleaned.count ? "..." : ""
            return prefix + String(cleaned[startIdx..<endIdx]).trimmingCharacters(in: .whitespaces) + suffix
        }

        let endIdx = cleaned.index(cleaned.startIndex, offsetBy: maxLength)
        return String(cleaned[..<endIdx]).trimmingCharacters(in: .whitespaces) + "..."
    }

    // MARK: - Schema Migration

    private static func migrateIfNeeded(
        connection: SQLiteConnection,
        defaultModelID: String,
        defaultDimension: Int
    ) throws {
        let version = try connection.userVersion()
        if version > currentSchemaVersion {
            throw StorageError.migrationFailed(
                version: version,
                message: "Search index schema version \(version) is newer than supported version \(currentSchemaVersion)"
            )
        }
        if version < 1 {
            do {
                try connection.inTransaction { conn in
                    try conn.execute(schemaV1SQL)
                    try conn.run(
                        "INSERT OR IGNORE INTO index_meta (key, value) VALUES ('embedding_model_id', ?);",
                        bindings: [.text(defaultModelID)]
                    )
                    try conn.run(
                        "INSERT OR IGNORE INTO index_meta (key, value) VALUES ('embedding_dimension', ?);",
                        bindings: [.text(String(defaultDimension))]
                    )
                    try conn.setUserVersion(1)
                }
            } catch let storageError as StorageError {
                throw StorageError.migrationFailed(
                    version: 1,
                    message: storageError.errorDescription ?? "Unknown search index schema v1 error"
                )
            }
        }
    }

    private static let schemaV1SQL = """
    CREATE TABLE IF NOT EXISTS index_meta (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS source_chunks (
        id TEXT PRIMARY KEY,
        snapshot_id TEXT NOT NULL,
        source_id TEXT NOT NULL,
        notebook_id TEXT NOT NULL,
        trust_tier TEXT NOT NULL,
        source_title TEXT NOT NULL,
        heading_path TEXT NOT NULL,
        chunk_index INTEGER NOT NULL,
        char_start INTEGER NOT NULL,
        char_end INTEGER NOT NULL,
        page_number INTEGER,
        text TEXT NOT NULL,
        text_sha256 TEXT NOT NULL,
        token_count INTEGER NOT NULL CHECK(token_count >= 0 AND token_count <= 400),
        embedding_model_id TEXT,
        vec_int8_blob BLOB NOT NULL,
        vec_f32_blob BLOB NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_source_chunks_notebook ON source_chunks(notebook_id, trust_tier);
    CREATE INDEX IF NOT EXISTS idx_source_chunks_source ON source_chunks(source_id);
    CREATE INDEX IF NOT EXISTS idx_source_chunks_snapshot_heading ON source_chunks(snapshot_id, heading_path);

    CREATE VIRTUAL TABLE IF NOT EXISTS chunks_fts USING fts5(
        chunk_id UNINDEXED,
        notebook_id UNINDEXED,
        source_id UNINDEXED,
        trust_tier UNINDEXED,
        source_title,
        heading_path,
        body,
        tokenize='porter unicode61'
    );

    CREATE TABLE IF NOT EXISTS notebook_centroid_cache (
        notebook_id TEXT NOT NULL,
        embedding_model_id TEXT NOT NULL,
        centroid_vec_blob BLOB NOT NULL,
        updated_at REAL NOT NULL,
        PRIMARY KEY (notebook_id, embedding_model_id)
    );

    CREATE TABLE IF NOT EXISTS concept_embedding_cache (
        concept_id TEXT NOT NULL,
        notebook_id TEXT NOT NULL,
        embedding_model_id TEXT NOT NULL,
        vec_int8_blob BLOB NOT NULL,
        vec_f32_blob BLOB NOT NULL,
        updated_at REAL NOT NULL,
        PRIMARY KEY (concept_id, embedding_model_id)
    );
    CREATE INDEX IF NOT EXISTS idx_concept_embedding_notebook ON concept_embedding_cache(notebook_id, embedding_model_id);
    """
}
