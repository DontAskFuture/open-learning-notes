import Foundation
import os

/// Lexicographically sortable 128-bit Universally Unique Lexicographically Sortable Identifier
/// (48-bit millisecond Unix timestamp + 80-bit cryptographic randomness, Crockford Base32).
public struct ULID: Hashable, Sendable, Comparable, CustomStringConvertible, LosslessStringConvertible {
    /// Upper 64 bits: bits 63..16 hold the 48-bit Unix millisecond timestamp; bits 15..0 hold random bits 79..64.
    public let high: UInt64
    /// Lower 64 bits: random bits 63..0.
    public let low: UInt64

    /// The all-zero ULID (`00000000000000000000000000`).
    public static let zero = ULID(high: 0, low: 0)

    /// Crockford Base32 encoding alphabet (strictly ASCII-sorted for lexicographical equivalence).
    private static let encodeAlphabet: [UInt8] = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ".utf8)

    /// Creates a ULID from raw 128-bit components.
    public init(high: UInt64, low: UInt64) {
        self.high = high
        self.low = low
    }

    /// Creates a ULID from a 48-bit millisecond timestamp and 80-bit random components.
    public init(timestampMs: UInt64, randomHigh16: UInt16, randomLow64: UInt64) {
        let clampedTimestamp = timestampMs & 0x0000_FFFF_FFFF_FFFF
        self.high = (clampedTimestamp << 16) | UInt64(randomHigh16)
        self.low = randomLow64
    }

    /// Parses a 26-character Crockford Base32 ULID string (case-insensitive; accepts I/L as 1, O as 0, ignores hyphens).
    public init?(_ string: String) {
        guard let parsed = Self.parse(string) else { return nil }
        self = parsed
    }

    /// Throwing parser for a 26-character Crockford Base32 ULID string.
    public static func parseOrThrow(_ string: String) throws -> ULID {
        guard let parsed = parse(string) else {
            throw DomainError.invalidULID(string)
        }
        return parsed
    }

    /// Generates a new strictly monotonic ULID using the process-wide shared monotonic generator.
    public static func generate(at date: Date = Date()) -> ULID {
        ULIDGenerator.shared.next(at: date)
    }

    /// 48-bit Unix epoch timestamp in milliseconds.
    public var timestampMs: UInt64 {
        high >> 16
    }

    /// Timestamp decoded as a `Date`.
    public var date: Date {
        Date(timeIntervalSince1970: Double(timestampMs) / 1000.0)
    }

    /// Lossless conversion to a 128-bit `UUID` (useful for bridging to Foundation APIs).
    public var uuid: UUID {
        let h = high.bigEndian
        let l = low.bigEndian
        let bytes: uuid_t = (
            UInt8(truncatingIfNeeded: h >> 0),
            UInt8(truncatingIfNeeded: h >> 8),
            UInt8(truncatingIfNeeded: h >> 16),
            UInt8(truncatingIfNeeded: h >> 24),
            UInt8(truncatingIfNeeded: h >> 32),
            UInt8(truncatingIfNeeded: h >> 40),
            UInt8(truncatingIfNeeded: h >> 48),
            UInt8(truncatingIfNeeded: h >> 56),
            UInt8(truncatingIfNeeded: l >> 0),
            UInt8(truncatingIfNeeded: l >> 8),
            UInt8(truncatingIfNeeded: l >> 16),
            UInt8(truncatingIfNeeded: l >> 24),
            UInt8(truncatingIfNeeded: l >> 32),
            UInt8(truncatingIfNeeded: l >> 40),
            UInt8(truncatingIfNeeded: l >> 48),
            UInt8(truncatingIfNeeded: l >> 56)
        )
        return UUID(uuid: bytes)
    }

    /// Canonical 26-character uppercase Crockford Base32 string representation.
    public var canonicalString: String {
        let t = high >> 16
        let rHigh = high & 0xFFFF
        let rLow = low
        let alphabet = Self.encodeAlphabet

        var chars = [UInt8](repeating: 0, count: 26)
        // Timestamp: 48 bits -> 10 chars (char 0 uses 3 bits)
        chars[0]  = alphabet[Int((t >> 45) & 0x1F)]
        chars[1]  = alphabet[Int((t >> 40) & 0x1F)]
        chars[2]  = alphabet[Int((t >> 35) & 0x1F)]
        chars[3]  = alphabet[Int((t >> 30) & 0x1F)]
        chars[4]  = alphabet[Int((t >> 25) & 0x1F)]
        chars[5]  = alphabet[Int((t >> 20) & 0x1F)]
        chars[6]  = alphabet[Int((t >> 15) & 0x1F)]
        chars[7]  = alphabet[Int((t >> 10) & 0x1F)]
        chars[8]  = alphabet[Int((t >> 5)  & 0x1F)]
        chars[9]  = alphabet[Int(t & 0x1F)]

        // Random: 80 bits -> 16 chars
        chars[10] = alphabet[Int((rHigh >> 11) & 0x1F)]
        chars[11] = alphabet[Int((rHigh >> 6)  & 0x1F)]
        chars[12] = alphabet[Int((rHigh >> 1)  & 0x1F)]
        chars[13] = alphabet[Int(((rHigh & 0x01) << 4) | ((rLow >> 60) & 0x0F))]
        chars[14] = alphabet[Int((rLow >> 55) & 0x1F)]
        chars[15] = alphabet[Int((rLow >> 50) & 0x1F)]
        chars[16] = alphabet[Int((rLow >> 45) & 0x1F)]
        chars[17] = alphabet[Int((rLow >> 40) & 0x1F)]
        chars[18] = alphabet[Int((rLow >> 35) & 0x1F)]
        chars[19] = alphabet[Int((rLow >> 30) & 0x1F)]
        chars[20] = alphabet[Int((rLow >> 25) & 0x1F)]
        chars[21] = alphabet[Int((rLow >> 20) & 0x1F)]
        chars[22] = alphabet[Int((rLow >> 15) & 0x1F)]
        chars[23] = alphabet[Int((rLow >> 10) & 0x1F)]
        chars[24] = alphabet[Int((rLow >> 5)  & 0x1F)]
        chars[25] = alphabet[Int(rLow & 0x1F)]

        return String(decoding: chars, as: UTF8.self)
    }

    public var description: String { canonicalString }

    public static func < (lhs: ULID, rhs: ULID) -> Bool {
        if lhs.high != rhs.high {
            return lhs.high < rhs.high
        }
        return lhs.low < rhs.low
    }

    private static func decodeValue(_ ascii: UInt8) -> UInt64? {
        switch ascii {
        case UInt8(ascii: "0"), UInt8(ascii: "O"), UInt8(ascii: "o"): return 0
        case UInt8(ascii: "1"), UInt8(ascii: "I"), UInt8(ascii: "i"), UInt8(ascii: "L"), UInt8(ascii: "l"): return 1
        case UInt8(ascii: "2"): return 2
        case UInt8(ascii: "3"): return 3
        case UInt8(ascii: "4"): return 4
        case UInt8(ascii: "5"): return 5
        case UInt8(ascii: "6"): return 6
        case UInt8(ascii: "7"): return 7
        case UInt8(ascii: "8"): return 8
        case UInt8(ascii: "9"): return 9
        case UInt8(ascii: "A"), UInt8(ascii: "a"): return 10
        case UInt8(ascii: "B"), UInt8(ascii: "b"): return 11
        case UInt8(ascii: "C"), UInt8(ascii: "c"): return 12
        case UInt8(ascii: "D"), UInt8(ascii: "d"): return 13
        case UInt8(ascii: "E"), UInt8(ascii: "e"): return 14
        case UInt8(ascii: "F"), UInt8(ascii: "f"): return 15
        case UInt8(ascii: "G"), UInt8(ascii: "g"): return 16
        case UInt8(ascii: "H"), UInt8(ascii: "h"): return 17
        case UInt8(ascii: "J"), UInt8(ascii: "j"): return 18
        case UInt8(ascii: "K"), UInt8(ascii: "k"): return 19
        case UInt8(ascii: "M"), UInt8(ascii: "m"): return 20
        case UInt8(ascii: "N"), UInt8(ascii: "n"): return 21
        case UInt8(ascii: "P"), UInt8(ascii: "p"): return 22
        case UInt8(ascii: "Q"), UInt8(ascii: "q"): return 23
        case UInt8(ascii: "R"), UInt8(ascii: "r"): return 24
        case UInt8(ascii: "S"), UInt8(ascii: "s"): return 25
        case UInt8(ascii: "T"), UInt8(ascii: "t"): return 26
        case UInt8(ascii: "V"), UInt8(ascii: "v"): return 27
        case UInt8(ascii: "W"), UInt8(ascii: "w"): return 28
        case UInt8(ascii: "X"), UInt8(ascii: "x"): return 29
        case UInt8(ascii: "Y"), UInt8(ascii: "y"): return 30
        case UInt8(ascii: "Z"), UInt8(ascii: "z"): return 31
        default: return nil
        }
    }

    private static func parse(_ string: String) -> ULID? {
        var values = [UInt64]()
        values.reserveCapacity(26)

        for byte in string.utf8 {
            if byte == UInt8(ascii: "-") { continue }
            guard let decoded = decodeValue(byte) else { return nil }
            values.append(decoded)
        }

        guard values.count == 26 else { return nil }
        // First character can only hold 3 bits (0..7) for a valid 128-bit ULID.
        guard values[0] <= 7 else { return nil }

        let t: UInt64 =
            (values[0] << 45) |
            (values[1] << 40) |
            (values[2] << 35) |
            (values[3] << 30) |
            (values[4] << 25) |
            (values[5] << 20) |
            (values[6] << 15) |
            (values[7] << 10) |
            (values[8] << 5)  |
            values[9]

        let rHigh: UInt64 =
            (values[10] << 11) |
            (values[11] << 6)  |
            (values[12] << 1)  |
            (values[13] >> 4)

        let rLow: UInt64 =
            ((values[13] & 0x0F) << 60) |
            (values[14] << 55) |
            (values[15] << 50) |
            (values[16] << 45) |
            (values[17] << 40) |
            (values[18] << 35) |
            (values[19] << 30) |
            (values[20] << 25) |
            (values[21] << 20) |
            (values[22] << 15) |
            (values[23] << 10) |
            (values[24] << 5)  |
            values[25]

        return ULID(high: (t << 16) | rHigh, low: rLow)
    }
}

extension ULID: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let ulid = ULID(raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid Crockford Base32 ULID: '\(raw)'"
            )
        }
        self = ulid
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(canonicalString)
    }
}

/// Thread-safe, strictly monotonic ULID generator.
/// Within the same millisecond (or on small backward clock steps), increments the 80-bit random payload
/// so generated ULIDs are always strictly increasing in both binary and lexicographical order.
public final class ULIDGenerator: Sendable {
    private struct State: Sendable {
        var hasLast: Bool = false
        var lastTimestampMs: UInt64 = 0
        var lastRandHigh: UInt16 = 0
        var lastRandLow: UInt64 = 0
    }

    public static let shared = ULIDGenerator()

    private let stateLock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    /// Returns the next strictly monotonic ULID for the provided timestamp.
    public func next(at date: Date = Date()) -> ULID {
        let rawMs = Int64((date.timeIntervalSince1970 * 1000.0).rounded(.down))
        let timestampMs = UInt64(max(0, rawMs)) & 0x0000_FFFF_FFFF_FFFF
        return next(timestampMs: timestampMs)
    }

    /// Returns the next strictly monotonic ULID for an explicit 48-bit millisecond epoch value.
    public func next(timestampMs: UInt64) -> ULID {
        let clampedMs = timestampMs & 0x0000_FFFF_FFFF_FFFF
        return stateLock.withLock { state in
            if state.hasLast && clampedMs <= state.lastTimestampMs {
                let (nextLow, overflowLow) = state.lastRandLow.addingReportingOverflow(1)
                if overflowLow {
                    let (nextHigh, overflowHigh) = state.lastRandHigh.addingReportingOverflow(1)
                    if overflowHigh {
                        // Overflowed all 80 random bits in a single millisecond; step forward 1 ms.
                        state.lastTimestampMs = (state.lastTimestampMs &+ 1) & 0x0000_FFFF_FFFF_FFFF
                        state.lastRandHigh = 0
                        state.lastRandLow = 0
                    } else {
                        state.lastRandHigh = nextHigh
                        state.lastRandLow = nextLow
                    }
                } else {
                    state.lastRandLow = nextLow
                }
                return ULID(
                    timestampMs: state.lastTimestampMs,
                    randomHigh16: state.lastRandHigh,
                    randomLow64: state.lastRandLow
                )
            }

            var rng = SystemRandomNumberGenerator()
            let rHigh = UInt16.random(in: UInt16.min ... UInt16.max, using: &rng)
            let rLow = UInt64.random(in: UInt64.min ... UInt64.max, using: &rng)

            state.hasLast = true
            state.lastTimestampMs = clampedMs
            state.lastRandHigh = rHigh
            state.lastRandLow = rLow

            return ULID(timestampMs: clampedMs, randomHigh16: rHigh, randomLow64: rLow)
        }
    }
}
