import CoreModels
import Foundation

/// Server-buffered, monotonically sequenced event broker supporting `seq`-resumable streaming
/// (`streamRunEvents(runID:afterSeq:)`) for both native macOS UI and V1.5 `/ws/v1` WebSockets
/// (PRD FR-6.4).
public actor RunEventBroker {
    private struct RunBuffer {
        var events: [GroundedAnswerEvent] = []
        var nextSeq: Int = 1
        var isFinished: Bool = false
        var terminalError: String?
        var subscribers: [UUID: AsyncThrowingStream<GroundedAnswerEvent, Error>.Continuation] = [:]
        var activeTask: Task<Void, Never>?
        var turnID: UUID?
        var providerKind: ProviderKind?
    }

    private var runs: [ULID: RunBuffer] = [:]
    private let maxRetainedRuns: Int

    public init(maxRetainedRuns: Int = 64) {
        self.maxRetainedRuns = max(8, maxRetainedRuns)
    }

    /// Registers a new run buffer before emitting events.
    public func createRun(runID: ULID, turnID: UUID? = nil, providerKind: ProviderKind? = nil) {
        pruneOldFinishedRunsIfNeeded()
        runs[runID] = RunBuffer(
            events: [],
            nextSeq: 1,
            isFinished: false,
            terminalError: nil,
            subscribers: [:],
            activeTask: nil,
            turnID: turnID,
            providerKind: providerKind
        )
    }

    /// Associates a cancellable background execution task and provider metadata with `runID`.
    public func attachTask(
        runID: ULID,
        task: Task<Void, Never>,
        turnID: UUID? = nil,
        providerKind: ProviderKind? = nil
    ) {
        guard var buffer = runs[runID] else { return }
        buffer.activeTask = task
        if let turnID { buffer.turnID = turnID }
        if let providerKind { buffer.providerKind = providerKind }
        runs[runID] = buffer
    }

    /// Appends a payload with the next monotonic `seq`, buffers it for replay, and fans out to live subscribers.
    @discardableResult
    public func append(runID: ULID, payload: GroundedAnswerPayload) -> GroundedAnswerEvent? {
        guard var buffer = runs[runID], !buffer.isFinished else { return nil }
        let seq = buffer.nextSeq
        buffer.nextSeq += 1
        let event = GroundedAnswerEvent(runID: runID, seq: seq, payload: payload)
        buffer.events.append(event)
        let activeSubscribers = Array(buffer.subscribers.values)
        runs[runID] = buffer

        for continuation in activeSubscribers {
            continuation.yield(event)
        }
        return event
    }

    /// Marks `runID` finished cleanly and closes all active subscriber streams.
    public func finish(runID: ULID) {
        guard var buffer = runs[runID], !buffer.isFinished else { return }
        buffer.isFinished = true
        buffer.activeTask = nil
        let activeSubscribers = Array(buffer.subscribers.values)
        buffer.subscribers.removeAll()
        runs[runID] = buffer

        for continuation in activeSubscribers {
            continuation.finish()
        }
    }

    /// Cancels an active run, emits a terminal `.failed` event if not yet finished, and returns
    /// `(turnID, providerKind)` so the caller can cancel any underlying provider turn.
    public func cancel(runID: ULID, reason: String = "Run cancelled") -> (turnID: UUID?, providerKind: ProviderKind?) {
        guard var buffer = runs[runID] else { return (nil, nil) }
        let task = buffer.activeTask
        let turnID = buffer.turnID
        let providerKind = buffer.providerKind
        buffer.activeTask = nil

        if !buffer.isFinished {
            let seq = buffer.nextSeq
            buffer.nextSeq += 1
            let event = GroundedAnswerEvent(
                runID: runID,
                seq: seq,
                payload: .failed(message: reason)
            )
            buffer.events.append(event)
            buffer.isFinished = true
            let activeSubscribers = Array(buffer.subscribers.values)
            buffer.subscribers.removeAll()
            runs[runID] = buffer

            task?.cancel()
            for continuation in activeSubscribers {
                continuation.yield(event)
                continuation.finish()
            }
        } else {
            runs[runID] = buffer
            task?.cancel()
        }

        return (turnID, providerKind)
    }

    /// Returns the last sequence number emitted for `runID`.
    public func lastSeq(for runID: ULID) -> Int {
        guard let buffer = runs[runID] else { return 0 }
        return buffer.nextSeq - 1
    }

    /// Returns buffered events strictly after `afterSeq`.
    public func bufferedEvents(runID: ULID, afterSeq: Int) -> [GroundedAnswerEvent] {
        guard let buffer = runs[runID] else { return [] }
        return buffer.events.filter { $0.seq > afterSeq }
    }

    /// Subscribes to `runID`, immediately replaying every buffered event with `seq > afterSeq`
    /// and continuing live until the run completes (zero gaps, zero duplicates).
    public nonisolated func stream(
        runID: ULID,
        afterSeq: Int = 0
    ) -> AsyncThrowingStream<GroundedAnswerEvent, Error> {
        let subscriberID = UUID()
        return AsyncThrowingStream { continuation in
            Task {
                await self.registerSubscriber(
                    runID: runID,
                    afterSeq: afterSeq,
                    subscriberID: subscriberID,
                    continuation: continuation
                )
            }
            continuation.onTermination = { _ in
                Task {
                    await self.removeSubscriber(runID: runID, subscriberID: subscriberID)
                }
            }
        }
    }

    private func registerSubscriber(
        runID: ULID,
        afterSeq: Int,
        subscriberID: UUID,
        continuation: AsyncThrowingStream<GroundedAnswerEvent, Error>.Continuation
    ) {
        guard var buffer = runs[runID] else {
            continuation.finish(
                throwing: DomainError.entityNotFound(entity: "LLMRun", id: runID.canonicalString)
            )
            return
        }

        for event in buffer.events where event.seq > afterSeq {
            continuation.yield(event)
        }

        if buffer.isFinished {
            continuation.finish()
            return
        }

        buffer.subscribers[subscriberID] = continuation
        runs[runID] = buffer
    }

    private func removeSubscriber(runID: ULID, subscriberID: UUID) {
        runs[runID]?.subscribers.removeValue(forKey: subscriberID)
    }

    private func pruneOldFinishedRunsIfNeeded() {
        guard runs.count >= maxRetainedRuns else { return }
        let finishedIDs = runs
            .filter { $0.value.isFinished }
            .map(\.key)
            .sorted()
        let toDrop = max(0, runs.count - maxRetainedRuns + 1)
        for id in finishedIDs.prefix(toDrop) {
            runs.removeValue(forKey: id)
        }
    }
}
