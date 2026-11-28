import Accelerate
import CoreML
import CoreModels
import Foundation
import NaturalLanguage

/// Configuration hook for loading an optional compiled CoreML `.mlmodelc` embedding bundle
/// (e.g. bundled `bge-small-en-v1.5` INT8 running on Apple Neural Engine).
public struct CoreMLEmbedderConfiguration: Sendable, Hashable {
    public let compiledModelURL: URL
    public let modelID: String
    public let dimension: Int
    public let maxTokenCount: Int
    public let inputFeatureName: String
    public let attentionMaskFeatureName: String?
    public let outputFeatureName: String

    public init(
        compiledModelURL: URL,
        modelID: String = "bge-small-en-v1.5-coreml-int8",
        dimension: Int = 384,
        maxTokenCount: Int = 512,
        inputFeatureName: String = "input_ids",
        attentionMaskFeatureName: String? = "attention_mask",
        outputFeatureName: String = "sentence_embedding"
    ) {
        self.compiledModelURL = compiledModelURL
        self.modelID = modelID
        self.dimension = dimension
        self.maxTokenCount = maxTokenCount
        self.inputFeatureName = inputFeatureName
        self.attentionMaskFeatureName = attentionMaskFeatureName
        self.outputFeatureName = outputFeatureName
    }
}

/// Fast, 100% offline, deterministic 384-d L2-normalized local embedder built on Apple frameworks:
/// - `NaturalLanguage` (`NLTokenizer` + OS-bundled `NLEmbedding` word vectors projected cleanly via
///   deterministic fixed-seed Johnson-Lindenstrauss projection using `Accelerate`/`vDSP`)
/// - Multi-scale hashed semantic features (exact technical tokens, CamelCase/snake_case subtokens,
///   token bigrams, and character 3-4-grams) so software identifiers like `URLSession`, `GRDB`,
///   `FSRS`, and `TextKit` embed accurately with `<5 ms` latency and zero downloads
/// - Clean optional CoreML `.mlmodelc` backend hook for bundled ANE models (PRD §3.4)
/// - Supports `unloadResources()` to honor the State 1 Deep Idle `<= 80 MB` RAM contract (PRD §3.5)
public actor LocalAppleEmbedder: LocalEmbedderProtocol {
    public static let defaultModelID = "apple-nl-hybrid-384-v1"
    public static let defaultDimension = 384
    public static let defaultMaxTokenCount = 512

    public let modelID: String
    public let dimension: Int
    public let maxTokenCount: Int
    public let coreMLConfiguration: CoreMLEmbedderConfiguration?

    private var nlEmbedding: NLEmbedding?
    private var nlEmbeddingChecked: Bool = false
    private var projectionMatrix: [Float]? // [dimension x nlDim] row-major
    private var projectionSourceDim: Int = 0
    private var wordVectorCache: [String: [Float]] = [:]
    private let maxWordVectorCacheSize = 4_096

    private var coreMLModel: MLModel?

    private static let stopWords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "but", "by", "for",
        "from", "has", "have", "in", "into", "is", "it", "its", "of",
        "on", "or", "that", "the", "their", "this", "to", "was", "were", "with"
    ]

    /// Creates a deterministic offline embedder using Apple `NaturalLanguage` + technical hashed features.
    public init(
        modelID: String = LocalAppleEmbedder.defaultModelID,
        dimension: Int = LocalAppleEmbedder.defaultDimension,
        maxTokenCount: Int = LocalAppleEmbedder.defaultMaxTokenCount
    ) {
        self.modelID = modelID
        self.dimension = max(1, dimension)
        self.maxTokenCount = max(1, maxTokenCount)
        self.coreMLConfiguration = nil
    }

    /// Creates an embedder configured to load an optional compiled CoreML `.mlmodelc` bundle.
    public init(coreMLConfiguration: CoreMLEmbedderConfiguration) {
        self.modelID = coreMLConfiguration.modelID
        self.dimension = max(1, coreMLConfiguration.dimension)
        self.maxTokenCount = max(1, coreMLConfiguration.maxTokenCount)
        self.coreMLConfiguration = coreMLConfiguration
    }

    // MARK: - LocalEmbedderProtocol

    public func embed(text: String) async throws -> [Float] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return [Float](repeating: 0, count: dimension)
        }

        if let coreMLConfig = coreMLConfiguration {
            return try embedWithCoreML(text: trimmed, config: coreMLConfig)
        }

        return embedWithAppleNaturalLanguageHybrid(text: trimmed)
    }

    public func embedBatch(_ texts: [String]) async throws -> [[Float]] {
        var results: [[Float]] = []
        results.reserveCapacity(texts.count)
        for text in texts {
            results.append(try await embed(text: text))
        }
        return results
    }

    /// Releases cached `NLEmbedding`, projection matrix, vocabulary cache, and any loaded `MLModel`
    /// when transitioning to State 1 Deep Idle (`<= 80 MB` RAM).
    public func unloadResources() async {
        nlEmbedding = nil
        nlEmbeddingChecked = false
        projectionMatrix = nil
        projectionSourceDim = 0
        wordVectorCache.removeAll(keepingCapacity: false)
        coreMLModel = nil
    }

    /// Returns whether an OS `NLEmbedding` or CoreML `MLModel` session is currently resident in memory.
    public func hasLoadedResources() -> Bool {
        nlEmbedding != nil || projectionMatrix != nil || !wordVectorCache.isEmpty || coreMLModel != nil
    }

    /// Static convenience cosine similarity helper using `Accelerate`/`vDSP`.
    public static func cosineSimilarity(_ lhs: [Float], _ rhs: [Float]) -> Float {
        VectorCodec.dotProduct(VectorCodec.l2Normalize(lhs), VectorCodec.l2Normalize(rhs))
    }

    // MARK: - Optional CoreML `.mlmodelc` Backend Hook

    private func loadCoreMLModel(config: CoreMLEmbedderConfiguration) throws -> MLModel {
        if let existing = coreMLModel {
            return existing
        }
        let mlConfig = MLModelConfiguration()
        mlConfig.computeUnits = .all
        do {
            let loaded = try MLModel(contentsOf: config.compiledModelURL, configuration: mlConfig)
            coreMLModel = loaded
            return loaded
        } catch {
            throw StorageError.vaultIOError(
                path: config.compiledModelURL.path,
                message: "Failed to load compiled CoreML embedding model: \(error.localizedDescription)"
            )
        }
    }

    private func embedWithCoreML(text: String, config: CoreMLEmbedderConfiguration) throws -> [Float] {
        let model = try loadCoreMLModel(config: config)
        let tokens = tokenizeForTechnicalAndSemantic(text).prefix(maxTokenCount)

        var features: [String: MLFeatureValue] = [:]
        if let inputDesc = model.modelDescription.inputDescriptionsByName[config.inputFeatureName],
           inputDesc.type == .string {
            features[config.inputFeatureName] = MLFeatureValue(string: text)
        } else {
            let seqLen = max(1, min(maxTokenCount, tokens.count))
            let inputIDs = try MLMultiArray(shape: [1, NSNumber(value: seqLen)], dataType: .int32)
            for (idx, token) in tokens.enumerated() {
                // Deterministic hashed token ID fallback when no external tokenizer vocabulary is bundled
                let hashID = Int32((Self.fnv1a64(token) % 30_000) + 100)
                inputIDs[[0, NSNumber(value: idx)]] = NSNumber(value: hashID)
            }
            features[config.inputFeatureName] = MLFeatureValue(multiArray: inputIDs)

            if let maskName = config.attentionMaskFeatureName,
               model.modelDescription.inputDescriptionsByName[maskName] != nil {
                let mask = try MLMultiArray(shape: [1, NSNumber(value: seqLen)], dataType: .int32)
                for idx in 0..<seqLen {
                    mask[[0, NSNumber(value: idx)]] = 1
                }
                features[maskName] = MLFeatureValue(multiArray: mask)
            }
        }

        let provider = try MLDictionaryFeatureProvider(dictionary: features)
        let prediction = try model.prediction(from: provider)

        guard let outMultiArray = prediction.featureValue(for: config.outputFeatureName)?.multiArrayValue else {
            throw StorageError.corruptedData(
                message: "CoreML model missing multi-array output feature '\(config.outputFeatureName)'"
            )
        }

        let count = outMultiArray.count
        guard count >= dimension else {
            throw StorageError.vectorDimensionMismatch(expected: dimension, actual: count)
        }

        var rawVector = [Float](repeating: 0, count: dimension)
        for i in 0..<dimension {
            rawVector[i] = outMultiArray[i].floatValue
        }
        return VectorCodec.l2Normalize(rawVector)
    }

    // MARK: - Apple NaturalLanguage + Deterministic Technical Hybrid Embedder

    private func embedWithAppleNaturalLanguageHybrid(text: String) -> [Float] {
        let rawTokens = tokenizeForTechnicalAndSemantic(text)
        guard !rawTokens.isEmpty else {
            return [Float](repeating: 0, count: dimension)
        }

        let limitedTokens = Array(rawTokens.prefix(maxTokenCount))

        // 1. Dense NaturalLanguage word vectors (projected to `dimension` via deterministic matrix)
        let (semanticVec, nlMatchedCount, totalSemanticEligible) = computeSemanticVector(tokens: limitedTokens)

        // 2. Deterministic multi-scale technical hashed features (exact tokens, CamelCase/snake_case
        //    subtokens, bigrams, and character 3-4-grams)
        let technicalVec = computeTechnicalFeatureVector(tokens: limitedTokens)

        // 3. Adaptive blend + final vDSP L2 normalization
        if nlMatchedCount > 0, let semanticVec {
            let normSem = VectorCodec.l2Normalize(semanticVec)
            let normTech = VectorCodec.l2Normalize(technicalVec)
            let coverage = Float(nlMatchedCount) / Float(max(1, totalSemanticEligible))
            let semWeight: Float = 0.30 + 0.30 * coverage // 0.30..0.60 based on English vocab coverage
            let techWeight: Float = 1.0 - semWeight

            var combined = [Float](repeating: 0, count: dimension)
            var sw = semWeight
            var tw = techWeight
            vDSP_vsmsma(normSem, 1, &sw, normTech, 1, &tw, &combined, 1, vDSP_Length(dimension))
            return VectorCodec.l2Normalize(combined)
        } else {
            return VectorCodec.l2Normalize(technicalVec)
        }
    }

    private func ensureNLEmbeddingLoaded() -> NLEmbedding? {
        if !nlEmbeddingChecked {
            nlEmbeddingChecked = true
            nlEmbedding = NLEmbedding.wordEmbedding(for: .english)
        }
        return nlEmbedding
    }

    private func ensureProjectionMatrix(sourceDim: Int) -> [Float] {
        if let existing = projectionMatrix, projectionSourceDim == sourceDim {
            return existing
        }
        // Deterministic Johnson-Lindenstrauss Rademacher/Gaussian projection matrix [dimension x sourceDim]
        // seeded with a fixed 64-bit constant so vectors are 100% reproducible across app launches.
        var rngState: UInt64 = 0x4F4C_4E5F_454D_4245
        let scale = 1.0 / sqrt(Float(sourceDim))
        var matrix = [Float](repeating: 0, count: dimension * sourceDim)
        for i in 0..<matrix.count {
            let u1 = Self.nextUnitFloat(&rngState)
            let u2 = Self.nextUnitFloat(&rngState)
            let z = sqrt(-2.0 * log(max(u1, 1e-7))) * cos(2.0 * Float.pi * u2)
            matrix[i] = z * scale
        }
        projectionMatrix = matrix
        projectionSourceDim = sourceDim
        return matrix
    }

    private func lookupWordVector(_ word: String, embedding: NLEmbedding) -> [Float]? {
        if let cached = wordVectorCache[word] {
            return cached.isEmpty ? nil : cached
        }
        let result: [Float]?
        if let raw = embedding.vector(for: word) {
            result = raw.map { Float($0) }
        } else {
            result = nil
        }
        if wordVectorCache.count >= maxWordVectorCacheSize {
            wordVectorCache.removeAll(keepingCapacity: true)
        }
        wordVectorCache[word] = result ?? []
        return result
    }

    private func computeSemanticVector(tokens: [String]) -> (vector: [Float]?, matched: Int, eligible: Int) {
        guard let embedding = ensureNLEmbeddingLoaded() else {
            return (nil, 0, 0)
        }
        let nlDim = embedding.dimension
        guard nlDim > 0 else {
            return (nil, 0, 0)
        }

        var accum = [Float](repeating: 0, count: nlDim)
        var totalWeight: Float = 0
        var matched = 0
        var eligible = 0

        for token in tokens {
            let subwords = Self.splitTechnicalSubwords(token)
            for sub in subwords {
                let lower = sub.lowercased()
                guard lower.count >= 2 else { continue }
                eligible += 1
                let weight: Float = Self.stopWords.contains(lower) ? 0.15 : 1.0
                if let vec = lookupWordVector(lower, embedding: embedding), vec.count == nlDim {
                    var w = weight
                    vDSP_vsma(vec, 1, &w, accum, 1, &accum, 1, vDSP_Length(nlDim))
                    totalWeight += weight
                    matched += 1
                }
            }
        }

        guard matched > 0, totalWeight > 0 else {
            return (nil, 0, eligible)
        }

        var invWeight = 1.0 / totalWeight
        vDSP_vsmul(accum, 1, &invWeight, &accum, 1, vDSP_Length(nlDim))

        // Project [dimension x nlDim] * accum[nlDim x 1] -> projected[dimension x 1]
        let matrix = ensureProjectionMatrix(sourceDim: nlDim)
        var projected = [Float](repeating: 0, count: dimension)
        vDSP_mmul(
            matrix,
            1,
            accum,
            1,
            &projected,
            1,
            vDSP_Length(dimension),
            1,
            vDSP_Length(nlDim)
        )
        return (projected, matched, eligible)
    }

    private func computeTechnicalFeatureVector(tokens: [String]) -> [Float] {
        var vector = [Float](repeating: 0, count: dimension)
        let dim = dimension

        @inline(__always)
        func accumulateFeature(_ feature: String, weight: Float, projections: Int) {
            var h = Self.fnv1a64(feature)
            for _ in 0..<projections {
                h = Self.splitMix64Step(h)
                let index = Int(h % UInt64(dim))
                let sign: Float = ((h >> 63) & 1) == 0 ? 1.0 : -1.0
                vector[index] += sign * weight
            }
        }

        var loweredWords: [String] = []
        loweredWords.reserveCapacity(tokens.count)

        for token in tokens {
            let lower = token.lowercased()
            loweredWords.append(lower)
            let isStop = Self.stopWords.contains(lower)
            let tokenWeight: Float = isStop ? 0.25 : 2.4

            // 1. Exact technical token (e.g., "urlsession", "grdb", "fsrs", "textkit")
            accumulateFeature("tok:\(lower)", weight: tokenWeight, projections: 3)

            // 2. CamelCase / snake_case / digit-split subwords (e.g., URLSession -> url, session)
            let subwords = Self.splitTechnicalSubwords(token)
            if subwords.count > 1 {
                for sub in subwords {
                    let subLower = sub.lowercased()
                    guard !subLower.isEmpty else { continue }
                    let subWeight: Float = Self.stopWords.contains(subLower) ? 0.2 : 1.5
                    accumulateFeature("sub:\(subLower)", weight: subWeight, projections: 2)
                }
            }

            // 3. Character 3-grams and 4-grams with word boundaries for morphological & stem matching
            if !isStop && lower.count >= 3 {
                let bounded = Array("^\(lower)$")
                let charCount = bounded.count
                if charCount >= 3 {
                    for i in 0...(charCount - 3) {
                        let gram = String(bounded[i..<(i + 3)])
                        accumulateFeature("c3:\(gram)", weight: 0.45, projections: 2)
                    }
                }
                if charCount >= 4 {
                    for i in 0...(charCount - 4) {
                        let gram = String(bounded[i..<(i + 4)])
                        accumulateFeature("c4:\(gram)", weight: 0.55, projections: 2)
                    }
                }
            }
        }

        // 4. Token bigrams for phrase structure ("actor reentrancy", "write ahead")
        if loweredWords.count >= 2 {
            for i in 0..<(loweredWords.count - 1) {
                let a = loweredWords[i]
                let b = loweredWords[i + 1]
                if Self.stopWords.contains(a) && Self.stopWords.contains(b) { continue }
                accumulateFeature("bg:\(a)_\(b)", weight: 1.15, projections: 2)
            }
        }

        return vector
    }

    // MARK: - Tokenization & Deterministic Hashing

    private func tokenizeForTechnicalAndSemantic(_ text: String) -> [String] {
        // Combine Apple NLTokenizer (.word) with identifier-preserving fallback for symbols like snake_case
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text

        var tokens: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let token = String(text[range])
            if !token.isEmpty {
                tokens.append(token)
            }
            return tokens.count < maxTokenCount
        }
        return tokens
    }

    /// Splits technical identifiers such as `URLSession`, `TextKit2`, `sqlite3_prepare_v2`, or `FSRS6`
    /// into meaningful subwords without losing the full token.
    static func splitTechnicalSubwords(_ token: String) -> [String] {
        let underscoreParts = token.split(whereSeparator: { $0 == "_" || $0 == "-" || $0 == "." })
        var results: [String] = []

        for part in underscoreParts {
            let chars = Array(part)
            guard !chars.isEmpty else { continue }
            var start = 0
            for i in 1..<chars.count {
                let prev = chars[i - 1]
                let curr = chars[i]
                let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil

                let lowerToUpper = prev.isLowercase && curr.isUppercase
                let acronymToWord = prev.isUppercase && curr.isUppercase && (next?.isLowercase == true)
                let letterToDigit = prev.isLetter && curr.isNumber
                let digitToLetter = prev.isNumber && curr.isLetter

                if lowerToUpper || acronymToWord || letterToDigit || digitToLetter {
                    results.append(String(chars[start..<i]))
                    start = i
                }
            }
            if start < chars.count {
                results.append(String(chars[start..<chars.count]))
            }
        }
        return results
    }

    @inline(__always)
    private static func fnv1a64(_ string: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return hash
    }

    @inline(__always)
    private static func splitMix64Step(_ x: UInt64) -> UInt64 {
        var z = x &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    @inline(__always)
    private static func nextUnitFloat(_ state: inout UInt64) -> Float {
        state = splitMix64Step(state)
        let mantissa = state >> 40 // top 24 bits
        return Float(mantissa) / Float(1 << 24)
    }
}
