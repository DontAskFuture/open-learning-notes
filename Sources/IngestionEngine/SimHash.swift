import CryptoKit
import Foundation

/// Deterministic SHA-256 hex digest helper backed by `CryptoKit`.
public enum SHA256Hasher {
    /// Computes the lowercase 64-character hex SHA-256 digest of a UTF-8 string.
    public static func hex(_ text: String) -> String {
        hex(Data(text.utf8))
    }

    /// Computes the lowercase 64-character hex SHA-256 digest of raw bytes.
    public static func hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { byte in
            let hi = hexChars[Int(byte >> 4)]
            let lo = hexChars[Int(byte & 0x0F)]
            return String([hi, lo])
        }.joined()
    }

    private static let hexChars: [Character] = Array("0123456789abcdef")
}

/// Deterministic 64-bit Charikar SimHash near-duplicate detector (PRD FR-3.2).
/// Uses stable FNV-1a + SplitMix64 feature hashing (cross-process deterministic, unlike Swift's `Hasher`)
/// over normalized word unigrams and overlapping 2-word shingles.
public enum SimHash {
    /// Default Hamming distance threshold for near-duplicate rejection (PRD FR-3.2: `<= 3`).
    public static let defaultNearDuplicateThreshold: Int = 3

    private static let stopWords: Set<String> = [
        "the", "and", "for", "that", "with", "this", "from", "are", "was", "were",
        "have", "has", "had", "not", "but", "you", "your", "can", "will", "into",
        "its", "their", "they", "them", "been", "being", "than", "then", "also"
    ]

    /// Computes a deterministic 64-bit SimHash fingerprint for `text`.
    public static func compute64(text: String) -> UInt64 {
        let tokens = tokenize(text)
        guard !tokens.isEmpty else { return 0 }

        var bitWeights = [Int](repeating: 0, count: 64)

        // Word unigram features (higher weight for content words, lower for stop words)
        for token in tokens {
            let weight = stopWords.contains(token) ? 1 : 3
            let hash = deterministicHash64(token)
            accumulate(hash: hash, weight: weight, into: &bitWeights)
        }

        // Overlapping 2-word shingles preserve local phrase ordering
        if tokens.count >= 2 {
            for index in 0..<(tokens.count - 1) {
                let shingle = tokens[index] + " " + tokens[index + 1]
                let hash = deterministicHash64(shingle)
                accumulate(hash: hash, weight: 2, into: &bitWeights)
            }
        }

        var fingerprint: UInt64 = 0
        for bit in 0..<64 {
            if bitWeights[bit] > 0 {
                fingerprint |= (UInt64(1) << UInt64(bit))
            }
        }
        return fingerprint
    }

    /// Computes the exact Hamming distance (`0...64`) between two 64-bit SimHash fingerprints.
    public static func hammingDistance(_ lhs: UInt64, _ rhs: UInt64) -> Int {
        (lhs ^ rhs).nonzeroBitCount
    }

    /// Returns `true` when two 64-bit SimHash fingerprints are within `threshold` (default `<= 3`) bits.
    public static func isNearDuplicate(
        _ lhs: UInt64,
        _ rhs: UInt64,
        threshold: Int = defaultNearDuplicateThreshold
    ) -> Bool {
        hammingDistance(lhs, rhs) <= threshold
    }

    private static func accumulate(hash: UInt64, weight: Int, into bitWeights: inout [Int]) {
        for bit in 0..<64 {
            if ((hash >> UInt64(bit)) & 1) == 1 {
                bitWeights[bit] += weight
            } else {
                bitWeights[bit] -= weight
            }
        }
    }

    private static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        current.reserveCapacity(16)

        for scalar in text.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                if current.count >= 2 {
                    tokens.append(current)
                }
                current.removeAll(keepingCapacity: true)
            }
        }
        if current.count >= 2 {
            tokens.append(current)
        }
        return tokens
    }

    /// Cross-process deterministic 64-bit hash: FNV-1a 64-bit followed by SplitMix64 avalanche finalizer.
    private static func deterministicHash64(_ value: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        // SplitMix64 finalizer for uniform bit distribution across all 64 bits
        var z = hash &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
