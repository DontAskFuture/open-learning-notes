import CoreModels
import Darwin
import Foundation
import os

// MARK: - Stderr 8 KB Ring Buffer

/// Thread-safe bounded ring buffer capturing the trailing bytes of a subprocess `stderr` stream.
public final class StderrRingBuffer: Sendable {
    public static let defaultCapacity = 8 * 1024

    private struct Storage: Sendable {
        var bytes: [UInt8] = []
        let capacity: Int
    }

    private let lock: OSAllocatedUnfairLock<Storage>

    public init(capacity: Int = StderrRingBuffer.defaultCapacity) {
        let safeCapacity = max(256, capacity)
        self.lock = OSAllocatedUnfairLock(initialState: Storage(bytes: [], capacity: safeCapacity))
    }

    public func append(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.withLock { state in
            if data.count >= state.capacity {
                let tailStart = data.index(data.endIndex, offsetBy: -state.capacity)
                state.bytes = Array(data[tailStart..<data.endIndex])
            } else {
                state.bytes.append(contentsOf: data)
                if state.bytes.count > state.capacity {
                    let overflow = state.bytes.count - state.capacity
                    state.bytes.removeFirst(overflow)
                }
            }
        }
    }

    public func append(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard !bytes.isEmpty else { return }
        append(Data(bytes))
    }

    public func snapshotData() -> Data {
        lock.withLock { Data($0.bytes) }
    }

    public func snapshotString() -> String {
        let data = snapshotData()
        return String(decoding: data, as: UTF8.self)
    }

    public var byteCount: Int {
        lock.withLock { $0.bytes.count }
    }
}

// MARK: - Async Line Channel (Multi-Turn Safe, Zero Cooperative Thread Blocking)

/// Cancellation-safe single-consumer async FIFO channel for framed stdout lines.
/// Allows sequential multi-turn reads from a persistent warm worker without losing buffered lines.
final class AsyncLineChannel: Sendable {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Data?, Error>
    }

    private struct State {
        var buffer: [Data] = []
        var bufferHead: Int = 0
        var isFinished: Bool = false
        var failure: Error?
        var waiter: Waiter?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func push(_ line: Data) {
        let toResume: CheckedContinuation<Data?, Error>? = lock.withLock { state in
            if state.isFinished || state.failure != nil {
                return nil
            }
            if let waiter = state.waiter {
                state.waiter = nil
                return waiter.continuation
            }
            state.buffer.append(line)
            return nil
        }
        toResume?.resume(returning: line)
    }

    func finish() {
        let toResume: CheckedContinuation<Data?, Error>? = lock.withLock { state in
            state.isFinished = true
            if let waiter = state.waiter {
                state.waiter = nil
                return waiter.continuation
            }
            return nil
        }
        toResume?.resume(returning: nil)
    }

    func fail(_ error: Error) {
        let toResume: CheckedContinuation<Data?, Error>? = lock.withLock { state in
            if state.failure == nil {
                state.failure = error
            }
            state.isFinished = true
            if let waiter = state.waiter {
                state.waiter = nil
                return waiter.continuation
            }
            return nil
        }
        toResume?.resume(throwing: error)
    }

    func nextLine() async throws -> Data? {
        // Fast path check before allocating cancellation/continuation state.
        if let fastResult: Result<Data?, Error> = lock.withLock({ state in
            if state.bufferHead < state.buffer.count {
                let item = state.buffer[state.bufferHead]
                state.bufferHead += 1
                if state.bufferHead > 64 && state.bufferHead * 2 >= state.buffer.count {
                    state.buffer.removeFirst(state.bufferHead)
                    state.bufferHead = 0
                }
                return .success(item)
            }
            if let failure = state.failure {
                return .failure(failure)
            }
            if state.isFinished {
                return .success(nil)
            }
            return nil
        }) {
            return try fastResult.get()
        }

        if Task.isCancelled {
            throw CancellationError()
        }

        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                enum ImmediateAction {
                    case yieldLine(Data)
                    case yieldEOF
                    case yieldError(Error)
                    case parked
                }

                let action: ImmediateAction = lock.withLock { state in
                    if state.bufferHead < state.buffer.count {
                        let item = state.buffer[state.bufferHead]
                        state.bufferHead += 1
                        if state.bufferHead > 64 && state.bufferHead * 2 >= state.buffer.count {
                            state.buffer.removeFirst(state.bufferHead)
                            state.bufferHead = 0
                        }
                        return .yieldLine(item)
                    }
                    if let failure = state.failure {
                        return .yieldError(failure)
                    }
                    if state.isFinished {
                        return .yieldEOF
                    }
                    if Task.isCancelled {
                        return .yieldError(CancellationError())
                    }
                    state.waiter = Waiter(id: waiterID, continuation: continuation)
                    return .parked
                }

                switch action {
                case .yieldLine(let data):
                    continuation.resume(returning: data)
                case .yieldEOF:
                    continuation.resume(returning: nil)
                case .yieldError(let error):
                    continuation.resume(throwing: error)
                case .parked:
                    break
                }
            }
        } onCancel: {
            let cancelledCont: CheckedContinuation<Data?, Error>? = lock.withLock { state in
                if let waiter = state.waiter, waiter.id == waiterID {
                    state.waiter = nil
                    return waiter.continuation
                }
                return nil
            }
            cancelledCont?.resume(throwing: CancellationError())
        }
    }
}

// MARK: - Process Exit & Termination Models

/// Decoded POSIX termination status of a subprocess.
public struct ProcessExitStatus: Sendable, Equatable {
    public let exitCode: Int32?
    public let terminationSignal: Int32?

    public init(exitCode: Int32?, terminationSignal: Int32?) {
        self.exitCode = exitCode
        self.terminationSignal = terminationSignal
    }

    public var isSuccess: Bool {
        exitCode == 0 && terminationSignal == nil
    }

    public static func fromWaitStatus(_ rawStatus: Int32) -> ProcessExitStatus {
        let low7 = rawStatus & 0x7F
        if low7 == 0 {
            let code = (rawStatus >> 8) & 0xFF
            return ProcessExitStatus(exitCode: code, terminationSignal: nil)
        } else if low7 != 0x7F {
            return ProcessExitStatus(exitCode: nil, terminationSignal: low7)
        } else {
            return ProcessExitStatus(exitCode: nil, terminationSignal: nil)
        }
    }
}

/// Result summary returned after a `setpgid` process-group teardown cascade.
public struct ProcessTerminationSummary: Sendable, Equatable {
    public let pgid: pid_t
    public let finalSignalSent: Int32?
    public let exitStatus: ProcessExitStatus?
    public let durationMs: Int
    public let processGroupEmpty: Bool

    public init(
        pgid: pid_t,
        finalSignalSent: Int32?,
        exitStatus: ProcessExitStatus?,
        durationMs: Int,
        processGroupEmpty: Bool
    ) {
        self.pgid = pgid
        self.finalSignalSent = finalSignalSent
        self.exitStatus = exitStatus
        self.durationMs = durationMs
        self.processGroupEmpty = processGroupEmpty
    }
}

/// Result of a bounded one-shot CLI invocation.
public struct OneShotCLIResult: Sendable {
    public let stdout: Data
    public let stderrTail: String
    public let exitStatus: ProcessExitStatus
    public let durationMs: Int

    public var stdoutString: String {
        String(decoding: stdout, as: UTF8.self)
    }
}

// MARK: - Managed Subprocess Handle

/// Managed subprocess executing in its own POSIX process group (`pgid == pid`).
/// Provides non-blocking framed NDJSON stdout reading (4 MB max/line), 8 KB stderr ring buffer,
/// `SIGPIPE`-safe stdin writing, RSS inspection, and zero-orphan `setpgid` cascade teardown.
public final class ManagedCLIProcess: Sendable {
    public static let maxLineBytes: Int = 4 * 1024 * 1024

    public let provider: ProviderKind
    public let pid: pid_t
    public let pgid: pid_t
    public let workingDirectory: URL
    public let executablePath: String
    public let arguments: [String]
    public let spawnedAt: Date

    private let stderrBuffer: StderrRingBuffer
    private let lineChannel: AsyncLineChannel
    private let ioQueue: DispatchQueue

    private struct FDState {
        var stdinFD: Int32
        var stdoutSource: (any DispatchSourceRead)?
        var stderrSource: (any DispatchSourceRead)?
        var processSource: (any DispatchSourceProcess)?
    }

    private struct ExitState {
        var status: ProcessExitStatus?
        var waiters: [CheckedContinuation<ProcessExitStatus, Never>] = []
    }

    private let fdLock: OSAllocatedUnfairLock<FDState>
    private let exitLock = OSAllocatedUnfairLock(initialState: ExitState())

    init(
        provider: ProviderKind,
        pid: pid_t,
        workingDirectory: URL,
        executablePath: String,
        arguments: [String],
        stdinWriteFD: Int32,
        stdoutReadFD: Int32,
        stderrReadFD: Int32,
        maxLineBytes: Int = ManagedCLIProcess.maxLineBytes
    ) {
        self.provider = provider
        self.pid = pid
        self.pgid = pid
        self.workingDirectory = workingDirectory
        self.executablePath = executablePath
        self.arguments = arguments
        self.spawnedAt = Date()
        self.stderrBuffer = StderrRingBuffer()
        self.lineChannel = AsyncLineChannel()
        self.ioQueue = DispatchQueue(label: "com.open-learning-notes.cli-io.\(pid)", qos: .userInitiated)
        self.fdLock = OSAllocatedUnfairLock(
            initialState: FDState(
                stdinFD: stdinWriteFD,
                stdoutSource: nil,
                stderrSource: nil,
                processSource: nil
            )
        )

        // Prevent SIGPIPE from killing the host process if child closes stdin early.
        _ = fcntl(stdinWriteFD, F_SETNOSIGPIPE, 1)

        // Set non-blocking mode on parent read ends for DispatchSourceRead draining.
        Self.setNonBlocking(stdoutReadFD)
        Self.setNonBlocking(stderrReadFD)

        setupReadersAndExitMonitor(
            stdoutReadFD: stdoutReadFD,
            stderrReadFD: stderrReadFD,
            maxLineBytes: maxLineBytes
        )
    }

    private static func setNonBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
    }

    private func setupReadersAndExitMonitor(
        stdoutReadFD: Int32,
        stderrReadFD: Int32,
        maxLineBytes: Int
    ) {
        let channel = self.lineChannel
        let stderrBuf = self.stderrBuffer
        let providerKind = self.provider

        // 1. Stdout framed line reader (4 MB max line).
        let stdoutSource = DispatchSource.makeReadSource(fileDescriptor: stdoutReadFD, queue: ioQueue)
        var pendingBytes = Data()
        pendingBytes.reserveCapacity(4096)
        var readChunk = [UInt8](repeating: 0, count: 16_384)
        var stdoutClosed = false

        stdoutSource.setEventHandler {
            guard !stdoutClosed else { return }
            while true {
                let n = Darwin.read(stdoutReadFD, &readChunk, readChunk.count)
                if n > 0 {
                    let count = Int(n)
                    var sliceStart = 0
                    for idx in 0..<count {
                        if readChunk[idx] == 0x0A { // '\n'
                            if idx > sliceStart {
                                pendingBytes.append(contentsOf: readChunk[sliceStart..<idx])
                            }
                            if pendingBytes.count > maxLineBytes {
                                stdoutClosed = true
                                channel.fail(
                                    ProviderError.protocolError(
                                        provider: providerKind,
                                        message: "CLI stdout line exceeded \(maxLineBytes) byte limit",
                                        stderrTail: stderrBuf.snapshotString()
                                    )
                                )
                                stdoutSource.cancel()
                                return
                            }
                            if pendingBytes.last == 0x0D { // strip '\r'
                                pendingBytes.removeLast()
                            }
                            let emitted = pendingBytes
                            pendingBytes = Data()
                            channel.push(emitted)
                            sliceStart = idx + 1
                        }
                    }
                    if sliceStart < count {
                        pendingBytes.append(contentsOf: readChunk[sliceStart..<count])
                        if pendingBytes.count > maxLineBytes {
                            stdoutClosed = true
                            channel.fail(
                                ProviderError.protocolError(
                                    provider: providerKind,
                                    message: "CLI stdout line exceeded \(maxLineBytes) byte limit",
                                    stderrTail: stderrBuf.snapshotString()
                                )
                            )
                            stdoutSource.cancel()
                            return
                        }
                    }
                } else if n == 0 {
                    // EOF on stdout
                    stdoutClosed = true
                    if !pendingBytes.isEmpty {
                        if pendingBytes.last == 0x0D {
                            pendingBytes.removeLast()
                        }
                        channel.push(pendingBytes)
                        pendingBytes.removeAll(keepingCapacity: false)
                    }
                    channel.finish()
                    stdoutSource.cancel()
                    return
                } else {
                    let err = errno
                    if err == EAGAIN || err == EWOULDBLOCK {
                        return
                    }
                    if err == EINTR {
                        continue
                    }
                    stdoutClosed = true
                    channel.finish()
                    stdoutSource.cancel()
                    return
                }
            }
        }
        stdoutSource.setCancelHandler {
            Darwin.close(stdoutReadFD)
        }

        // 2. Stderr 8 KB ring buffer reader.
        let stderrSource = DispatchSource.makeReadSource(fileDescriptor: stderrReadFD, queue: ioQueue)
        var stderrChunk = [UInt8](repeating: 0, count: 4096)
        stderrSource.setEventHandler {
            while true {
                let n = Darwin.read(stderrReadFD, &stderrChunk, stderrChunk.count)
                if n > 0 {
                    stderrChunk.withUnsafeBufferPointer { buf in
                        let sub = UnsafeBufferPointer(start: buf.baseAddress, count: Int(n))
                        stderrBuf.append(sub)
                    }
                } else if n == 0 {
                    stderrSource.cancel()
                    return
                } else {
                    let err = errno
                    if err == EAGAIN || err == EWOULDBLOCK {
                        return
                    }
                    if err == EINTR {
                        continue
                    }
                    stderrSource.cancel()
                    return
                }
            }
        }
        stderrSource.setCancelHandler {
            Darwin.close(stderrReadFD)
        }

        // 3. Process exit monitor.
        let procSource = DispatchSource.makeProcessSource(
            identifier: pid,
            eventMask: .exit,
            queue: ioQueue
        )
        procSource.setEventHandler { [weak self] in
            self?.tryReapNonBlocking()
            procSource.cancel()
        }

        fdLock.withLock { state in
            state.stdoutSource = stdoutSource
            state.stderrSource = stderrSource
            state.processSource = procSource
        }

        stdoutSource.resume()
        stderrSource.resume()
        procSource.resume()

        // Catch processes that exited before DispatchSourceProcess was armed.
        ioQueue.async { [weak self] in
            self?.tryReapNonBlocking()
        }
    }

    // MARK: - Stdin Writing

    /// Writes a single UTF-8 NDJSON line (appending `\n`) safely with `SIGPIPE` disabled.
    public func writeLine(_ line: String) throws {
        var data = Data(line.utf8)
        data.append(0x0A)
        try writeData(data)
    }

    /// Encodes a Codable value as compact single-line JSON + `\n` and writes to stdin.
    public func writeJSONLine<T: Encodable>(_ payload: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        var data = try encoder.encode(payload)
        data.append(0x0A)
        try writeData(data)
    }

    /// Writes raw bytes to stdin, handling partial writes and `EINTR` / `EPIPE`.
    public func writeData(_ data: Data) throws {
        guard !data.isEmpty else { return }
        let fd = fdLock.withLock { $0.stdinFD }
        guard fd >= 0 else {
            throw ProviderError.protocolError(
                provider: provider,
                message: "Cannot write to closed stdin pipe",
                stderrTail: stderrTail()
            )
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < rawBuffer.count {
                let written = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
                if written > 0 {
                    offset += written
                } else if written == -1 {
                    let err = errno
                    if err == EINTR {
                        continue
                    }
                    throw ProviderError.protocolError(
                        provider: provider,
                        message: "Failed writing to CLI stdin (errno \(err): \(String(cString: strerror(err))))",
                        stderrTail: stderrTail()
                    )
                } else {
                    break
                }
            }
        }
    }

    /// Closes the child's stdin pipe cleanly (idempotent).
    public func closeStdin() {
        let fdToClose: Int32 = fdLock.withLock { state in
            let current = state.stdinFD
            state.stdinFD = -1
            return current
        }
        if fdToClose >= 0 {
            Darwin.close(fdToClose)
        }
    }

    // MARK: - Framed Stdout Reading

    /// Reads the next raw newline-delimited stdout line, or `nil` on EOF.
    public func nextRawLine() async throws -> Data? {
        try await lineChannel.nextLine()
    }

    /// Reads the next valid JSON object/array line from stdout, skipping blank lines and
    /// non-JSON startup banners/spinners (PRD Section 4.2).
    public func nextNDJSONLine() async throws -> Data? {
        while let line = try await lineChannel.nextLine() {
            guard Self.looksLikeValidJSONFrame(line) else {
                continue
            }
            return line
        }
        return nil
    }

    /// Reads the next valid NDJSON line with a strict per-read timeout.
    public func nextNDJSONLine(timeoutSeconds: TimeInterval) async throws -> Data? {
        let clamped = max(0.05, timeoutSeconds)
        return try await withThrowingTaskGroup(of: Data?.self) { group in
            group.addTask {
                try await self.nextNDJSONLine()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(clamped * 1_000_000_000))
                throw ProviderError.timeout(provider: self.provider, timeoutSeconds: clamped)
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else {
                return nil
            }
            return first
        }
    }

    /// Checks whether a stdout line is a valid JSON object/array frame (filtering startup banners).
    public static func looksLikeValidJSONFrame(_ line: Data) -> Bool {
        guard let firstNonWS = line.first(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D && $0 != 0x0A }) else {
            return false
        }
        guard firstNonWS == 0x7B || firstNonWS == 0x5B else { // '{' or '['
            return false
        }
        return (try? JSONSerialization.jsonObject(with: line, options: [])) != nil
    }

    // MARK: - Inspection & Reaping

    public func stderrTail() -> String {
        stderrBuffer.snapshotString()
    }

    /// Current exit status if the child has already exited and been reaped, otherwise `nil`.
    public var currentExitStatus: ProcessExitStatus? {
        exitLock.withLock { $0.status }
    }

    public var isRunning: Bool {
        tryReapNonBlocking()
        return exitLock.withLock { $0.status == nil }
    }

    /// Current resident set size (RSS) in bytes using Darwin `proc_pidinfo`. Returns 0 if exited.
    public func residentMemoryBytes() -> UInt64 {
        guard isRunning else { return 0 }
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        let result = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size)
        guard result == size else { return 0 }
        return info.pti_resident_size
    }

    /// Checks whether every process in this process group (`-pgid`) has exited and been reaped.
    public func isProcessGroupEmpty() -> Bool {
        tryReapNonBlocking()
        if Darwin.kill(-pgid, 0) == -1 && errno == ESRCH {
            return true
        }
        return false
    }

    @discardableResult
    func tryReapNonBlocking() -> ProcessExitStatus? {
        if let existing = exitLock.withLock({ $0.status }) {
            return existing
        }
        var rawStatus: Int32 = 0
        let res = Darwin.waitpid(pid, &rawStatus, WNOHANG)
        if res == pid {
            let status = ProcessExitStatus.fromWaitStatus(rawStatus)
            recordExit(status)
            return status
        } else if res == -1 && errno == ECHILD {
            let fallback = ProcessExitStatus(exitCode: nil, terminationSignal: nil)
            recordExit(fallback)
            return fallback
        }
        return nil
    }

    private func recordExit(_ status: ProcessExitStatus) {
        let waiters: [CheckedContinuation<ProcessExitStatus, Never>] = exitLock.withLock { state in
            if state.status != nil {
                return []
            }
            state.status = status
            let existing = state.waiters
            state.waiters.removeAll(keepingCapacity: false)
            return existing
        }
        for waiter in waiters {
            waiter.resume(returning: status)
        }
    }

    /// Awaits process termination asynchronously without blocking any cooperative thread.
    public func waitForExit() async -> ProcessExitStatus {
        tryReapNonBlocking()
        return await withCheckedContinuation { continuation in
            let alreadyExited: ProcessExitStatus? = exitLock.withLock { state in
                if let status = state.status {
                    return status
                }
                state.waiters.append(continuation)
                return nil
            }
            if let status = alreadyExited {
                continuation.resume(returning: status)
            }
        }
    }

    /// Zero-orphan `setpgid` teardown cascade: `SIGINT` (500 ms) -> `SIGTERM` (500 ms) -> `SIGKILL` to `-pgid`.
    /// Continues escalation until BOTH the primary child is reaped AND `-pgid` reports `ESRCH` (zero orphans).
    @discardableResult
    public func terminateCascade(
        sigintGraceMs: Int = 500,
        sigtermGraceMs: Int = 500,
        sigkillWaitMs: Int = 1000
    ) async -> ProcessTerminationSummary {
        let start = ContinuousClock.now
        closeStdin()

        if isProcessGroupEmpty() && currentExitStatus != nil {
            let elapsed = Self.elapsedMs(since: start)
            cancelIOIfExited()
            return ProcessTerminationSummary(
                pgid: pgid,
                finalSignalSent: nil,
                exitStatus: currentExitStatus,
                durationMs: elapsed,
                processGroupEmpty: true
            )
        }

        let stages: [(Int32, Int)] = [
            (SIGINT, max(50, sigintGraceMs)),
            (SIGTERM, max(50, sigtermGraceMs)),
            (SIGKILL, max(100, sigkillWaitMs))
        ]

        var lastSignal: Int32?
        for (sig, graceMs) in stages {
            lastSignal = sig
            _ = Darwin.kill(-pgid, sig)

            let deadline = ContinuousClock.now + .milliseconds(graceMs)
            while ContinuousClock.now < deadline {
                if isProcessGroupEmpty() && currentExitStatus != nil {
                    cancelIOIfExited()
                    return ProcessTerminationSummary(
                        pgid: pgid,
                        finalSignalSent: lastSignal,
                        exitStatus: currentExitStatus,
                        durationMs: Self.elapsedMs(since: start),
                        processGroupEmpty: true
                    )
                }
                try? await Task.sleep(nanoseconds: 10_000_000) // 10 ms poll
            }
        }

        // Final non-blocking reap check after SIGKILL wait.
        _ = tryReapNonBlocking()
        let empty = isProcessGroupEmpty()
        cancelIOIfExited()

        return ProcessTerminationSummary(
            pgid: pgid,
            finalSignalSent: lastSignal,
            exitStatus: currentExitStatus,
            durationMs: Self.elapsedMs(since: start),
            processGroupEmpty: empty
        )
    }

    private func cancelIOIfExited() {
        let sources = fdLock.withLock { state -> (
            (any DispatchSourceRead)?,
            (any DispatchSourceRead)?,
            (any DispatchSourceProcess)?
        ) in
            let tuple = (state.stdoutSource, state.stderrSource, state.processSource)
            state.stdoutSource = nil
            state.stderrSource = nil
            state.processSource = nil
            return tuple
        }
        sources.0?.cancel()
        sources.1?.cancel()
        sources.2?.cancel()
        lineChannel.finish()
    }

    private static func elapsedMs(since start: ContinuousClock.Instant) -> Int {
        let d = ContinuousClock.now - start
        let ms = Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1e15
        return max(0, Int(ms.rounded()))
    }
}

// MARK: - CLI Error Classification

/// Maps process exit status, termination signals, and stderr/stdout diagnostics into typed `ProviderError`.
public enum CLIErrorClassifier: Sendable {
    public static func classify(
        provider: ProviderKind,
        exitStatus: ProcessExitStatus?,
        stderrTail: String,
        messageText: String? = nil,
        apiErrorCode: String? = nil,
        httpStatusCode: Int? = nil
    ) -> ProviderError {
        let combinedLower = [stderrTail, messageText ?? "", apiErrorCode ?? ""]
            .joined(separator: "\n")
            .lowercased()

        // 1. Explicit SIGKILL (signal 9 or exit code 137) or other fatal signal.
        if let sig = exitStatus?.terminationSignal {
            return .processKilled(provider: provider, signal: sig, stderrTail: stderrTail)
        }
        if exitStatus?.exitCode == 137 {
            return .processKilled(provider: provider, signal: SIGKILL, stderrTail: stderrTail)
        }
        if combinedLower.contains("killed: 9") || combinedLower.contains("code signature invalid") {
            return .processKilled(provider: provider, signal: SIGKILL, stderrTail: stderrTail)
        }

        // 2. Authentication failures.
        if httpStatusCode == 401
            || apiErrorCode == "authentication_failed"
            || combinedLower.contains("authentication_failed")
            || combinedLower.contains("failed to authenticate")
            || combinedLower.contains("oauth session expired")
            || combinedLower.contains("not logged in")
            || combinedLower.contains("\"loggedin\": false")
            || combinedLower.contains("\"loggedin\":false")
            || combinedLower.contains("invalid api key")
            || combinedLower.contains("unauthorized")
            || combinedLower.contains("please log in")
        {
            let guidance: String
            switch provider {
            case .claudeCode:
                guidance = "Run `claude auth login` in Terminal to refresh your Claude Code session."
            case .antigravity:
                guidance = "Run `agy login` in Terminal to sign in to Antigravity."
            case .directAPI:
                guidance = "Verify your API key in Settings -> Direct API."
            default:
                guidance = "Authenticate \(provider.rawValue) before retrying."
            }
            let detail = (messageText?.isEmpty == false ? messageText! : stderrTail).trimmingCharacters(in: .whitespacesAndNewlines)
            let fullGuidance = detail.isEmpty ? guidance : "\(detail) — \(guidance)"
            return .notAuthenticated(provider: provider, guidance: fullGuidance)
        }

        // 3. 429 / Quota window / Rate limits.
        if httpStatusCode == 429
            || apiErrorCode == "rate_limit"
            || combinedLower.contains("429")
            || combinedLower.contains("rate limit")
            || combinedLower.contains("rate_limit")
            || combinedLower.contains("too many requests")
            || combinedLower.contains("quota")
            || combinedLower.contains("5-hour")
            || combinedLower.contains("5 hour")
            || combinedLower.contains("usage limit")
            || combinedLower.contains("limit reached")
        {
            let detail = (messageText?.isEmpty == false ? messageText! : stderrTail).trimmingCharacters(in: .whitespacesAndNewlines)
            if combinedLower.contains("quota")
                || combinedLower.contains("5-hour")
                || combinedLower.contains("5 hour")
                || combinedLower.contains("usage limit")
                || combinedLower.contains("limit reached")
            {
                let window = extractQuotaWindow(from: detail)
                return .quotaExhausted(
                    provider: provider,
                    windowDescription: window,
                    message: detail.isEmpty ? "Subscription quota window exhausted." : detail
                )
            } else {
                let retryAfter = extractRetryAfterSeconds(from: detail)
                return .rateLimited(
                    provider: provider,
                    retryAfterSeconds: retryAfter,
                    message: detail.isEmpty ? "Rate limited by upstream provider." : detail
                )
            }
        }

        // 4. 403 / Policy rejection.
        if httpStatusCode == 403
            || combinedLower.contains("403")
            || combinedLower.contains("forbidden")
            || combinedLower.contains("policy")
            || combinedLower.contains("terms of service")
            || combinedLower.contains("account suspended")
        {
            let detail = (messageText?.isEmpty == false ? messageText! : stderrTail).trimmingCharacters(in: .whitespacesAndNewlines)
            return .forbiddenOrPolicyRejected(
                provider: provider,
                statusCode: httpStatusCode ?? 403,
                message: detail.isEmpty ? "Request rejected by provider policy (403)." : detail
            )
        }

        // 5. Fallback protocol error.
        let detail = (messageText?.isEmpty == false ? messageText! : stderrTail).trimmingCharacters(in: .whitespacesAndNewlines)
        let exitSummary = exitStatus?.exitCode.map { " (exit \($0))" } ?? ""
        return .protocolError(
            provider: provider,
            message: detail.isEmpty ? "CLI process failed\(exitSummary)" : detail,
            stderrTail: stderrTail.isEmpty ? nil : stderrTail
        )
    }

    private static func extractRetryAfterSeconds(from text: String) -> Int? {
        let pattern = #"(?i)(?:retry[- ]after|try again in|wait)\s*[:=]?\s*(\d+)\s*(?:s|sec|seconds?)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges >= 2,
              let numRange = Range(match.range(at: 1), in: text)
        else { return nil }
        return Int(text[numRange])
    }

    private static func extractQuotaWindow(from text: String) -> String? {
        let lower = text.lowercased()
        if lower.contains("5-hour") || lower.contains("5 hour") {
            return "5-hour rolling window"
        }
        if lower.contains("daily") {
            return "daily window"
        }
        return nil
    }
}

// MARK: - Hardened CLIProcessRunner Actor

/// Hardened subprocess runner implementing all PRD Section 4.2 security invariants:
/// 1. Login-shell `PATH` discovery cached once at launch (`$SHELL -lc 'printf "%s" "$PATH"'`, 2 s timeout)
///    merged with `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`, plus optional binary overrides.
/// 2. Isolated Mode A empty `0555` sandbox `cwd` (`~/Library/Caches/open-learning-notes/sandbox-empty`, verified empty)
///    plus minimal sanitized environment (zero leaked API keys/tokens from parent environment).
/// 3. Zero-orphan `setpgid` process-group management (`POSIX_SPAWN_SETPGROUP`) with
///    `SIGINT (500 ms) -> SIGTERM (500 ms) -> SIGKILL` cascade to `-pgid`.
/// 4. Framed NDJSON stdout reader (4 MB max/line) + 8 KB stderr ring buffer -> typed `ProviderError`.
public actor CLIProcessRunner {
    public struct Configuration: Sendable {
        public let sandboxEmptyDirectory: URL
        public let binaryOverrides: [ProviderKind: String]
        public let discoverLoginShellPath: Bool
        public let loginShellTimeoutSeconds: TimeInterval
        public let additionalSearchPaths: [String]

        public init(
            sandboxEmptyDirectory: URL = CLIProcessRunner.defaultSandboxEmptyDirectory,
            binaryOverrides: [ProviderKind: String] = [:],
            discoverLoginShellPath: Bool = true,
            loginShellTimeoutSeconds: TimeInterval = 2.0,
            additionalSearchPaths: [String] = []
        ) {
            self.sandboxEmptyDirectory = sandboxEmptyDirectory
            self.binaryOverrides = binaryOverrides
            self.discoverLoginShellPath = discoverLoginShellPath
            self.loginShellTimeoutSeconds = loginShellTimeoutSeconds
            self.additionalSearchPaths = additionalSearchPaths
        }
    }

    public static var defaultSandboxEmptyDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/open-learning-notes/sandbox-empty", isDirectory: true)
    }

    private static let allowedProxyEnvKeys: [String] = [
        "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
        "http_proxy", "https_proxy", "all_proxy", "no_proxy"
    ]

    private let configuration: Configuration
    private var binaryOverrides: [ProviderKind: String]
    private var cachedSearchPaths: [String]?
    private var activeProcesses: [pid_t: ManagedCLIProcess] = [:]

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        self.binaryOverrides = configuration.binaryOverrides
    }

    // MARK: - Binary Override & Login-Shell PATH Discovery

    public func setBinaryOverride(_ path: String?, for provider: ProviderKind) {
        if let path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            binaryOverrides[provider] = path
        } else {
            binaryOverrides.removeValue(forKey: provider)
        }
    }

    /// Discovers login-shell `PATH` once (bounded to 2 s timeout) and caches the merged search paths.
    public func resolvedSearchPaths() async -> [String] {
        if let cached = cachedSearchPaths {
            return cached
        }

        var rawEntries: [String] = []
        rawEntries.append(contentsOf: configuration.additionalSearchPaths)

        if configuration.discoverLoginShellPath {
            if let shellPath = await probeLoginShellPATH(timeoutSeconds: configuration.loginShellTimeoutSeconds) {
                rawEntries.append(contentsOf: shellPath.split(separator: ":").map(String.init))
            }
        }

        if let processPath = ProcessInfo.processInfo.environment["PATH"] {
            rawEntries.append(contentsOf: processPath.split(separator: ":").map(String.init))
        }

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        rawEntries.append(contentsOf: [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "/usr/bin",
            "/bin"
        ])

        var seen = Set<String>()
        var merged: [String] = []
        for entry in rawEntries {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !seen.contains(trimmed) else { continue }
            seen.insert(trimmed)
            merged.append(trimmed)
        }

        cachedSearchPaths = merged
        return merged
    }

    /// Resolves an executable binary path using optional user override first, then cached merged `PATH`.
    public func resolveBinary(for provider: ProviderKind, defaultName: String) async throws -> String {
        if let overridePath = binaryOverrides[provider] {
            let expanded = (overridePath as NSString).expandingTildeInPath
            if FileManager.default.isExecutableFile(atPath: expanded) {
                return expanded
            }
            throw ProviderError.binaryNotFound(provider: provider, searchedPaths: [expanded])
        }

        if defaultName.hasPrefix("/") {
            if FileManager.default.isExecutableFile(atPath: defaultName) {
                return defaultName
            }
            throw ProviderError.binaryNotFound(provider: provider, searchedPaths: [defaultName])
        }

        let paths = await resolvedSearchPaths()
        for dir in paths {
            let candidate = (dir as NSString).appendingPathComponent(defaultName)
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }

        throw ProviderError.binaryNotFound(provider: provider, searchedPaths: paths)
    }

    private func probeLoginShellPATH(timeoutSeconds: TimeInterval) async -> String? {
        let envShell = ProcessInfo.processInfo.environment["SHELL"]
        let shellPath: String
        if let envShell, FileManager.default.isExecutableFile(atPath: envShell) {
            shellPath = envShell
        } else {
            shellPath = "/bin/zsh"
        }

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let probeEnv: [String: String] = [
            "HOME": home,
            "LANG": "en_US.UTF-8",
            "TERM": "dumb",
            "NO_COLOR": "1"
        ]

        guard let proc = try? Self.spawnPosix(
            provider: .claudeCode,
            executablePath: shellPath,
            arguments: ["-lc", #"printf "%s" "$PATH""#],
            workingDirectory: URL(fileURLWithPath: "/tmp", isDirectory: true),
            environment: probeEnv
        ) else {
            return nil
        }
        proc.closeStdin()

        let result: Data? = await withTaskGroup(of: Data?.self) { group in
            group.addTask {
                var collected = Data()
                while let line = try? await proc.nextRawLine() {
                    if !collected.isEmpty {
                        collected.append(0x0A)
                    }
                    collected.append(line)
                }
                _ = await proc.waitForExit()
                return collected
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(0.1, timeoutSeconds) * 1_000_000_000))
                await proc.terminateCascade(sigintGraceMs: 100, sigtermGraceMs: 100, sigkillWaitMs: 200)
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }

        if proc.isRunning {
            await proc.terminateCascade(sigintGraceMs: 100, sigtermGraceMs: 100, sigkillWaitMs: 200)
        }

        guard let data = result, !data.isEmpty else { return nil }
        let raw = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }

    // MARK: - Mode A Sandbox Directory & Minimal Environment Hardening

    /// Ensures the Mode A sandbox working directory exists, is NOT a symlink, is completely empty,
    /// and has `0555` (read + execute, zero write) permissions.
    public func prepareModeASandboxDirectory() throws -> URL {
        let dirURL = configuration.sandboxEmptyDirectory
        let path = dirURL.path
        let fm = FileManager.default

        var st = stat()
        if Darwin.lstat(path, &st) == 0 {
            let fileType = st.st_mode & S_IFMT
            guard fileType == S_IFDIR else {
                throw DomainError.securityPolicyViolation(
                    reason: "Mode A sandbox path is not a real directory (symlink or file): \(path)"
                )
            }
        } else {
            let parent = dirURL.deletingLastPathComponent()
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            try fm.createDirectory(at: dirURL, withIntermediateDirectories: false)
        }

        // Verify directory is strictly empty before locking permissions.
        let contents = try fm.contentsOfDirectory(atPath: path)
        guard contents.isEmpty else {
            throw DomainError.securityPolicyViolation(
                reason: "Mode A sandbox directory must be empty, found \(contents.count) item(s) in \(path)"
            )
        }

        // Enforce 0555 (r-xr-xr-x) permissions.
        if Darwin.chmod(path, 0o555) != 0 {
            let err = errno
            throw DomainError.securityPolicyViolation(
                reason: "Failed to enforce 0555 permissions on Mode A sandbox directory \(path): errno \(err)"
            )
        }

        var verified = stat()
        guard Darwin.lstat(path, &verified) == 0 else {
            throw DomainError.securityPolicyViolation(
                reason: "Unable to stat Mode A sandbox directory after chmod: \(path)"
            )
        }
        let perms = verified.st_mode & 0o777
        guard perms == 0o555 else {
            throw DomainError.securityPolicyViolation(
                reason: "Mode A sandbox directory permissions expected 0555, observed \(String(perms, radix: 8))"
            )
        }

        return dirURL
    }

    /// Constructs the minimal sanitized environment for CLI subprocesses.
    /// Explicitly omits parent secrets/API keys and forwards only safe baseline + proxy variables.
    public func buildSanitizedEnvironment(
        extraEnvironment: [String: String] = [:]
    ) async -> [String: String] {
        let searchPaths = await resolvedSearchPaths()
        let parentEnv = ProcessInfo.processInfo.environment
        let home = parentEnv["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path

        var env: [String: String] = [
            "HOME": home,
            "PATH": searchPaths.joined(separator: ":"),
            "LANG": "en_US.UTF-8",
            "NO_COLOR": "1",
            "TERM": "dumb"
        ]

        for proxyKey in Self.allowedProxyEnvKeys {
            if let value = parentEnv[proxyKey], !value.isEmpty {
                env[proxyKey] = value
            }
        }

        for (key, value) in extraEnvironment {
            env[key] = value
        }

        return env
    }

    // MARK: - Spawning & Lifecycle

    /// Spawns a managed CLI subprocess in its own process group (`setpgid`) with Mode A hardening.
    public func spawn(
        provider: ProviderKind,
        executablePath: String,
        arguments: [String],
        trustMode: ExecutionTrustMode = .closedWorldNoTools,
        extraEnvironment: [String: String] = [:],
        maxLineBytes: Int = ManagedCLIProcess.maxLineBytes
    ) async throws -> ManagedCLIProcess {
        let cwd: URL
        switch trustMode {
        case .closedWorldNoTools:
            cwd = try prepareModeASandboxDirectory()
        case .readOnlyWorkspace(let rootURL):
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: rootURL.path, isDirectory: &isDir), isDir.boolValue else {
                throw DomainError.securityPolicyViolation(
                    reason: "Mode B readOnlyRoot does not exist or is not a directory: \(rootURL.path)"
                )
            }
            cwd = rootURL
        }

        let env = await buildSanitizedEnvironment(extraEnvironment: extraEnvironment)
        let proc = try Self.spawnPosix(
            provider: provider,
            executablePath: executablePath,
            arguments: arguments,
            workingDirectory: cwd,
            environment: env,
            maxLineBytes: maxLineBytes
        )
        activeProcesses[proc.pid] = proc
        return proc
    }

    /// Runs a bounded one-shot command, collecting stdout, 8 KB stderr tail, and exit status.
    /// Automatically tears down the entire process group on timeout or task cancellation.
    public func runOneShot(
        provider: ProviderKind,
        executablePath: String,
        arguments: [String],
        stdinData: Data? = nil,
        trustMode: ExecutionTrustMode = .closedWorldNoTools,
        timeoutSeconds: TimeInterval = 30.0,
        extraEnvironment: [String: String] = [:]
    ) async throws -> OneShotCLIResult {
        let start = ContinuousClock.now
        let process = try await spawn(
            provider: provider,
            executablePath: executablePath,
            arguments: arguments,
            trustMode: trustMode,
            extraEnvironment: extraEnvironment
        )

        if let stdinData {
            try process.writeData(stdinData)
        }
        process.closeStdin()

        do {
            let (stdoutData, exitStatus) = try await withTaskCancellationHandler {
                try await withThrowingTaskGroup(of: (Data, ProcessExitStatus).self) { group in
                    group.addTask {
                        var output = Data()
                        var firstLine = true
                        while let line = try await process.nextRawLine() {
                            if !firstLine {
                                output.append(0x0A)
                            }
                            firstLine = false
                            output.append(line)
                        }
                        let status = await process.waitForExit()
                        return (output, status)
                    }
                    group.addTask {
                        let clamped = max(0.05, timeoutSeconds)
                        try await Task.sleep(nanoseconds: UInt64(clamped * 1_000_000_000))
                        await process.terminateCascade()
                        throw ProviderError.timeout(provider: provider, timeoutSeconds: clamped)
                    }
                    defer { group.cancelAll() }
                    guard let res = try await group.next() else {
                        let status = await process.waitForExit()
                        return (Data(), status)
                    }
                    return res
                }
            } onCancel: {
                Task {
                    await process.terminateCascade()
                }
            }

            // Ensure any leftover grandchild in the process group is reaped cleanly.
            if !process.isProcessGroupEmpty() {
                await process.terminateCascade()
            }
            unregister(pid: process.pid)

            let elapsed = Self.elapsedMs(since: start)
            return OneShotCLIResult(
                stdout: stdoutData,
                stderrTail: process.stderrTail(),
                exitStatus: exitStatus,
                durationMs: elapsed
            )
        } catch {
            await process.terminateCascade()
            unregister(pid: process.pid)
            throw error
        }
    }

    public func terminate(_ process: ManagedCLIProcess) async -> ProcessTerminationSummary {
        let summary = await process.terminateCascade()
        activeProcesses.removeValue(forKey: process.pid)
        return summary
    }

    public func unregister(pid: pid_t) {
        activeProcesses.removeValue(forKey: pid)
    }

    /// Reaps every tracked child process group (used on shutdown, window close, and memory pressure).
    public func terminateAllProcesses() async {
        let processes = Array(activeProcesses.values)
        activeProcesses.removeAll()
        await withTaskGroup(of: Void.self) { group in
            for proc in processes {
                group.addTask {
                    _ = await proc.terminateCascade()
                }
            }
        }
    }

    public var trackedProcessCount: Int {
        activeProcesses.count
    }

    // MARK: - Low-Level `posix_spawn` with `POSIX_SPAWN_SETPGROUP` & `addchdir_np`

    private static func spawnPosix(
        provider: ProviderKind,
        executablePath: String,
        arguments: [String],
        workingDirectory: URL,
        environment: [String: String],
        maxLineBytes: Int = ManagedCLIProcess.maxLineBytes
    ) throws -> ManagedCLIProcess {
        var stdinFDs: [Int32] = [-1, -1]
        var stdoutFDs: [Int32] = [-1, -1]
        var stderrFDs: [Int32] = [-1, -1]

        func closeAllPipes() {
            for fd in stdinFDs + stdoutFDs + stderrFDs where fd >= 0 {
                Darwin.close(fd)
            }
        }

        guard Darwin.pipe(&stdinFDs) == 0,
              Darwin.pipe(&stdoutFDs) == 0,
              Darwin.pipe(&stderrFDs) == 0
        else {
            let err = errno
            closeAllPipes()
            throw ProviderError.protocolError(
                provider: provider,
                message: "pipe() failed while spawning CLI (errno \(err))",
                stderrTail: nil
            )
        }

        // Prevent FD leaks into concurrently spawned child processes.
        for fd in stdinFDs + stdoutFDs + stderrFDs {
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        }

        var fileActions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&fileActions) == 0 else {
            closeAllPipes()
            throw ProviderError.protocolError(
                provider: provider,
                message: "posix_spawn_file_actions_init failed",
                stderrTail: nil
            )
        }
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        // Wire child stdin/stdout/stderr (dup2 clears FD_CLOEXEC on 0, 1, 2 in child).
        posix_spawn_file_actions_adddup2(&fileActions, stdinFDs[0], STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, stdoutFDs[1], STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, stderrFDs[1], STDERR_FILENO)

        // Atomically set child cwd to the verified sandbox directory before exec.
        let chdirStatus = workingDirectory.path.withCString { cPath in
            posix_spawn_file_actions_addchdir_np(&fileActions, cPath)
        }
        guard chdirStatus == 0 else {
            closeAllPipes()
            throw ProviderError.protocolError(
                provider: provider,
                message: "posix_spawn_file_actions_addchdir_np failed (errno \(chdirStatus))",
                stderrTail: nil
            )
        }

        var spawnAttrs: posix_spawnattr_t?
        guard posix_spawnattr_init(&spawnAttrs) == 0 else {
            closeAllPipes()
            throw ProviderError.protocolError(
                provider: provider,
                message: "posix_spawnattr_init failed",
                stderrTail: nil
            )
        }
        defer { posix_spawnattr_destroy(&spawnAttrs) }

        // Put child into its own process group (pgid == child pid) and close extraneous FDs by default.
        let flags = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)
        posix_spawnattr_setflags(&spawnAttrs, flags)
        posix_spawnattr_setpgroup(&spawnAttrs, 0)

        let argvStrings = [executablePath] + arguments
        let envStrings = environment.sorted(by: { $0.key < $1.key }).map { "\($0.key)=\($0.value)" }

        let cArgv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) } + [nil]
        let cEnvp: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) } + [nil]
        defer {
            for ptr in cArgv where ptr != nil { free(ptr) }
            for ptr in cEnvp where ptr != nil { free(ptr) }
        }

        var childPID: pid_t = 0
        let spawnErr = executablePath.withCString { cExec in
            posix_spawn(&childPID, cExec, &fileActions, &spawnAttrs, cArgv, cEnvp)
        }

        guard spawnErr == 0 else {
            closeAllPipes()
            if spawnErr == ENOENT || spawnErr == EACCES {
                throw ProviderError.binaryNotFound(provider: provider, searchedPaths: [executablePath])
            }
            throw ProviderError.protocolError(
                provider: provider,
                message: "posix_spawn failed for '\(executablePath)' (errno \(spawnErr): \(String(cString: strerror(spawnErr))))",
                stderrTail: nil
            )
        }

        // Close child-side pipe ends in parent immediately.
        Darwin.close(stdinFDs[0])
        Darwin.close(stdoutFDs[1])
        Darwin.close(stderrFDs[1])

        return ManagedCLIProcess(
            provider: provider,
            pid: childPID,
            workingDirectory: workingDirectory,
            executablePath: executablePath,
            arguments: arguments,
            stdinWriteFD: stdinFDs[1],
            stdoutReadFD: stdoutFDs[0],
            stderrReadFD: stderrFDs[0],
            maxLineBytes: maxLineBytes
        )
    }

    private static func elapsedMs(since start: ContinuousClock.Instant) -> Int {
        let d = ContinuousClock.now - start
        let ms = Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1e15
        return max(0, Int(ms.rounded()))
    }
}
