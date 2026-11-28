import CoreModels
import Foundation
import Testing

@Suite("ULID Generation, Parsing & Monotonicity")
struct ULIDTests {
    @Test("Canonical 26-char Crockford Base32 round-trip and timestamp preservation")
    func roundTripAndTimestamp() throws {
        let fixedMs: UInt64 = 1_732_750_000_123
        let original = ULID(timestampMs: fixedMs, randomHigh16: 0xABCD, randomLow64: 0x0123_4567_89AB_CDEF)
        let encoded = original.canonicalString

        #expect(encoded.count == 26)
        #expect(original.timestampMs == fixedMs)

        let decoded = try #require(ULID(encoded))
        #expect(decoded == original)
        #expect(decoded.high == original.high)
        #expect(decoded.low == original.low)
        #expect(decoded.timestampMs == fixedMs)
        #expect(abs(decoded.date.timeIntervalSince1970 - (Double(fixedMs) / 1000.0)) < 0.001)
    }

    @Test("Crockford case-insensitivity, I/L/O normalization, and hyphen stripping")
    func crockfordNormalization() throws {
        let canonical = "01J8Z01234ABCDEFGHJKMNPQRS"
        let baseline = try #require(ULID(canonical))
        // Substitute 0->o/O, 1->I/l, lowercase letters, and add hyphens (26 Base32 chars total)
        let messyWithI = "oIj8z-oI234-abcdefghjkmnpqrs"
        let messyWithL = "OlJ8Z-Ol234-abcdefghjkmnpqrs"
        #expect(try #require(ULID(messyWithI)) == baseline)
        #expect(try #require(ULID(messyWithL)) == baseline)
    }

    @Test("Rejects invalid lengths, invalid characters, and 128-bit overflow")
    func invalidInputsRejected() {
        #expect(ULID("too-short") == nil)
        #expect(ULID("01J8Z01234ABCDEFGHJKMNPQRU") == nil) // 'U' is forbidden in Crockford Base32
        #expect(ULID("80000000000000000000000000") == nil) // First char > '7' overflows 128 bits
        #expect(ULID("7ZZZZZZZZZZZZZZZZZZZZZZZZZ") != nil) // Max valid 128-bit ULID
        #expect(ULID("00000000000000000000000000") == .zero)
    }

    @Test("Strictly monotonic ordering within same millisecond and across backward clock steps")
    func monotonicOrdering() {
        let generator = ULIDGenerator()
        let fixedMs: UInt64 = 1_750_000_000_000
        var generated: [ULID] = []
        generated.reserveCapacity(2_000)

        for index in 0..<2_000 {
            // Even simulate a 5-second backward clock step halfway through
            let ms = index < 1_000 ? fixedMs : (fixedMs - 5_000)
            generated.append(generator.next(timestampMs: ms))
        }

        for i in 1..<generated.count {
            #expect(generated[i - 1] < generated[i])
            #expect(generated[i - 1].canonicalString < generated[i].canonicalString)
        }
    }

    @Test("Thread-safe concurrent generation produces zero duplicates")
    func concurrentThreadSafety() async {
        let generator = ULIDGenerator()
        let allIDs = await withTaskGroup(of: [ULID].self) { group in
            for _ in 0..<8 {
                group.addTask {
                    (0..<250).map { _ in generator.next() }
                }
            }
            var collected: [ULID] = []
            for await batch in group {
                collected.append(contentsOf: batch)
            }
            return collected
        }

        #expect(allIDs.count == 2_000)
        #expect(Set(allIDs).count == 2_000)
    }

    @Test("Codable encodes as canonical 26-char JSON string")
    func codableRoundTrip() throws {
        struct Wrapper: Codable, Equatable {
            let id: ULID
        }
        let original = Wrapper(id: .generate())
        let data = try JSONEncoder().encode(original)
        let jsonString = try #require(String(data: data, encoding: .utf8))
        #expect(jsonString.contains(original.id.canonicalString))

        let decoded = try JSONDecoder().decode(Wrapper.self, from: data)
        #expect(decoded == original)
    }
}
