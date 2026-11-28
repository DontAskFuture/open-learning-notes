import CoreModels
import Foundation

/// Summary returned after an idempotent append-only JSONL vault backup export.
public struct VaultBackupResult: Sendable, Hashable {
    public let reviewEventsURL: URL
    public let studyItemsURL: URL
    public let appendedReviewEventCount: Int
    public let appendedStudyItemCount: Int

    public init(
        reviewEventsURL: URL,
        studyItemsURL: URL,
        appendedReviewEventCount: Int,
        appendedStudyItemCount: Int
    ) {
        self.reviewEventsURL = reviewEventsURL
        self.studyItemsURL = studyItemsURL
        self.appendedReviewEventCount = appendedReviewEventCount
        self.appendedStudyItemCount = appendedStudyItemCount
    }
}

/// Append-only, idempotent JSONL exporter for canonical `ReviewEvent` and `StudyItem` durability
/// under `<vault>/state/backups/` (PRD Section 3.4 & Section 6.2).
///
/// - `review_events.jsonl`: deduplicates strictly by immutable client `ULID`, appending only
///   previously unexported events in `(reviewedAt, id)` replay order.
/// - `study_items.jsonl`: appends a new snapshot line only when a `StudyItem` is newly created
///   or its serialized state changed since the latest exported line for that `id`.
public struct VaultBackupExporter: Sendable {
    public static let reviewEventsFilename = "review_events.jsonl"
    public static let studyItemsFilename = "study_items.jsonl"

    private struct IDEnvelope: Decodable {
        let id: ULID
    }

    public init() {}

    @discardableResult
    public func export(
        reviewEvents: [ReviewEvent],
        studyItems: [StudyItem],
        to directoryURL: URL
    ) throws -> VaultBackupResult {
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        } catch {
            throw StorageError.vaultIOError(
                path: directoryURL.path,
                message: "Unable to create backup directory: \(error.localizedDescription)"
            )
        }

        let reviewEventsURL = directoryURL.appendingPathComponent(Self.reviewEventsFilename)
        let studyItemsURL = directoryURL.appendingPathComponent(Self.studyItemsFilename)

        let encoder = Self.makeEncoder()
        let decoder = Self.makeDecoder()

        let appendedReviews = try appendReviewEvents(
            reviewEvents,
            to: reviewEventsURL,
            encoder: encoder,
            decoder: decoder
        )
        let appendedStudyItems = try appendStudyItems(
            studyItems,
            to: studyItemsURL,
            encoder: encoder,
            decoder: decoder
        )

        return VaultBackupResult(
            reviewEventsURL: reviewEventsURL,
            studyItemsURL: studyItemsURL,
            appendedReviewEventCount: appendedReviews,
            appendedStudyItemCount: appendedStudyItems
        )
    }

    /// Reads all unique `ReviewEvent` records from `<directoryURL>/review_events.jsonl`.
    public func readReviewEvents(from directoryURL: URL) throws -> [ReviewEvent] {
        let fileURL = directoryURL.appendingPathComponent(Self.reviewEventsFilename)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        let decoder = Self.makeDecoder()
        let lines = try readNonEmptyLines(from: fileURL)
        var seen: Set<ULID> = []
        var result: [ReviewEvent] = []
        result.reserveCapacity(lines.count)

        for line in lines {
            let event: ReviewEvent
            do {
                event = try decoder.decode(ReviewEvent.self, from: line)
            } catch {
                throw StorageError.corruptedData(
                    message: "Failed to decode ReviewEvent from \(fileURL.path): \(error.localizedDescription)"
                )
            }
            if seen.insert(event.id).inserted {
                result.append(event)
            }
        }
        return result
    }

    /// Reads the latest snapshot of each `StudyItem` (last-line-wins) from `<directoryURL>/study_items.jsonl`.
    public func readLatestStudyItems(from directoryURL: URL) throws -> [StudyItem] {
        let fileURL = directoryURL.appendingPathComponent(Self.studyItemsFilename)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        let decoder = Self.makeDecoder()
        let lines = try readNonEmptyLines(from: fileURL)
        var latestByID: [ULID: StudyItem] = [:]
        var order: [ULID] = []

        for line in lines {
            let item: StudyItem
            do {
                item = try decoder.decode(StudyItem.self, from: line)
            } catch {
                throw StorageError.corruptedData(
                    message: "Failed to decode StudyItem from \(fileURL.path): \(error.localizedDescription)"
                )
            }
            if latestByID[item.id] == nil {
                order.append(item.id)
            }
            latestByID[item.id] = item
        }
        return order.compactMap { latestByID[$0] }
    }

    // MARK: - Private Helpers

    private func appendReviewEvents(
        _ events: [ReviewEvent],
        to fileURL: URL,
        encoder: JSONEncoder,
        decoder: JSONDecoder
    ) throws -> Int {
        var existingIDs: Set<ULID> = []
        if FileManager.default.fileExists(atPath: fileURL.path) {
            for line in try readNonEmptyLines(from: fileURL) {
                if let env = try? decoder.decode(IDEnvelope.self, from: line) {
                    existingIDs.insert(env.id)
                }
            }
        }

        let sorted = events.sorted { lhs, rhs in
            if lhs.reviewedAt != rhs.reviewedAt {
                return lhs.reviewedAt < rhs.reviewedAt
            }
            return lhs.id < rhs.id
        }

        var buffer = Data()
        var appendedCount = 0
        for event in sorted {
            guard existingIDs.insert(event.id).inserted else { continue }
            let encoded = try encodeLine(event, encoder: encoder, path: fileURL.path)
            buffer.append(encoded)
            buffer.append(0x0A) // '\n'
            appendedCount += 1
        }

        try ensureFileAndAppend(buffer, to: fileURL)
        return appendedCount
    }

    private func appendStudyItems(
        _ items: [StudyItem],
        to fileURL: URL,
        encoder: JSONEncoder,
        decoder: JSONDecoder
    ) throws -> Int {
        var lastLineByID: [ULID: Data] = [:]
        if FileManager.default.fileExists(atPath: fileURL.path) {
            for line in try readNonEmptyLines(from: fileURL) {
                if let env = try? decoder.decode(IDEnvelope.self, from: line) {
                    lastLineByID[env.id] = line
                }
            }
        }

        let sorted = items.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt < rhs.createdAt
            }
            return lhs.id < rhs.id
        }

        var buffer = Data()
        var appendedCount = 0
        for item in sorted {
            let encoded = try encodeLine(item, encoder: encoder, path: fileURL.path)
            if lastLineByID[item.id] == encoded {
                continue
            }
            lastLineByID[item.id] = encoded
            buffer.append(encoded)
            buffer.append(0x0A)
            appendedCount += 1
        }

        try ensureFileAndAppend(buffer, to: fileURL)
        return appendedCount
    }

    private func encodeLine<T: Encodable>(_ value: T, encoder: JSONEncoder, path: String) throws -> Data {
        do {
            return try encoder.encode(value)
        } catch {
            throw StorageError.vaultIOError(
                path: path,
                message: "Failed to serialize backup JSONL record: \(error.localizedDescription)"
            )
        }
    }

    private func readNonEmptyLines(from fileURL: URL) throws -> [Data] {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw StorageError.vaultIOError(
                path: fileURL.path,
                message: "Failed to read backup JSONL file: \(error.localizedDescription)"
            )
        }
        return data
            .split(separator: 0x0A, omittingEmptySubsequences: true)
            .map { slice in
                var line = Data(slice)
                if line.last == 0x0D { // strip trailing '\r' if present
                    line.removeLast()
                }
                return line
            }
            .filter { !$0.isEmpty }
    }

    private func ensureFileAndAppend(_ buffer: Data, to fileURL: URL) throws {
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            guard FileManager.default.createFile(atPath: fileURL.path, contents: Data()) else {
                throw StorageError.vaultIOError(
                    path: fileURL.path,
                    message: "Unable to create backup JSONL file"
                )
            }
        }
        guard !buffer.isEmpty else { return }

        do {
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: buffer)
            try handle.synchronize()
        } catch {
            throw StorageError.vaultIOError(
                path: fileURL.path,
                message: "Failed to append to backup JSONL file: \(error.localizedDescription)"
            )
        }
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .deferredToDate
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .deferredToDate
        return decoder
    }
}
