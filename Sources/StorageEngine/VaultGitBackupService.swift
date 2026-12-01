import CoreModels
import Darwin
import Foundation
import os
import SQLite3

// MARK: - Public Value Types

/// Auto-backup scheduling cadence for `<vault>` Git synchronization.
public enum GitBackupCadence: String, Codable, Sendable, CaseIterable, Hashable {
    case manual
    case every15Minutes
    case hourly
    case every6Hours

    public var displayName: String {
        switch self {
        case .manual:
            return "Manual only"
        case .every15Minutes:
            return "Every 15 minutes"
        case .hourly:
            return "Hourly"
        case .every6Hours:
            return "Every 6 hours"
        }
    }

    /// Interval in seconds between automatic background syncs, or `nil` for manual-only mode.
    public var intervalSeconds: TimeInterval? {
        switch self {
        case .manual:
            return nil
        case .every15Minutes:
            return 15 * 60
        case .hourly:
            return 60 * 60
        case .every6Hours:
            return 6 * 60 * 60
        }
    }
}

/// Persisted local configuration for Vault Git Backup (`<vault>/state/git-backup-config.json`).
/// Never stores credentials or personal access tokens.
public struct GitBackupConfig: Codable, Sendable, Hashable {
    public var isEnabled: Bool
    public var remoteURL: String
    public var branch: String
    public var cadence: GitBackupCadence
    public var includeSQLDump: Bool
    public var lastKnownRepoWebURL: String?

    public init(
        isEnabled: Bool = false,
        remoteURL: String = "",
        branch: String = "main",
        cadence: GitBackupCadence = .hourly,
        includeSQLDump: Bool = true,
        lastKnownRepoWebURL: String? = nil
    ) {
        self.isEnabled = isEnabled
        self.remoteURL = remoteURL
        self.branch = branch
        self.cadence = cadence
        self.includeSQLDump = includeSQLDump
        self.lastKnownRepoWebURL = lastKnownRepoWebURL
    }
}

/// High-level lifecycle state of the vault Git backup service.
public enum GitBackupRunState: String, Codable, Sendable, Hashable {
    case idle
    case syncing
    case succeeded
    case failed
    case unconfigured
}

/// Observable status snapshot surfaced to the desktop Settings UI and CoreEngine callers.
public struct GitBackupStatus: Codable, Sendable, Hashable {
    public var state: GitBackupRunState
    public var lastSyncedAt: Date?
    public var lastCommitSHA: String?
    public var lastCommitMessage: String?
    public var lastChangedFileCount: Int
    public var nextScheduledSyncAt: Date?
    public var lastError: String?
    public var remoteURL: String
    public var isGitInitialized: Bool

    public init(
        state: GitBackupRunState = .unconfigured,
        lastSyncedAt: Date? = nil,
        lastCommitSHA: String? = nil,
        lastCommitMessage: String? = nil,
        lastChangedFileCount: Int = 0,
        nextScheduledSyncAt: Date? = nil,
        lastError: String? = nil,
        remoteURL: String = "",
        isGitInitialized: Bool = false
    ) {
        self.state = state
        self.lastSyncedAt = lastSyncedAt
        self.lastCommitSHA = lastCommitSHA
        self.lastCommitMessage = lastCommitMessage
        self.lastChangedFileCount = lastChangedFileCount
        self.nextScheduledSyncAt = nextScheduledSyncAt
        self.lastError = lastError
        self.remoteURL = remoteURL
        self.isGitInitialized = isGitInitialized
    }
}

/// Outcome returned by `VaultGitBackupService.syncNow(exportBackup:)`.
public struct GitBackupResult: Codable, Sendable, Hashable {
    public let didCommit: Bool
    public let didPush: Bool
    public let commitSHA: String?
    public let changedFilesCount: Int
    public let dumpedSQLBytes: Int
    public let syncedAt: Date
    public let summary: String

    public init(
        didCommit: Bool,
        didPush: Bool,
        commitSHA: String?,
        changedFilesCount: Int,
        dumpedSQLBytes: Int,
        syncedAt: Date,
        summary: String
    ) {
        self.didCommit = didCommit
        self.didPush = didPush
        self.commitSHA = commitSHA
        self.changedFilesCount = changedFilesCount
        self.dumpedSQLBytes = dumpedSQLBytes
        self.syncedAt = syncedAt
        self.summary = summary
    }
}

/// Typed errors thrown by `VaultGitBackupService`.
public enum GitBackupError: Error, LocalizedError, Sendable, Hashable {
    case gitNotFound
    case sqlite3NotFound
    case ghCLINotFound
    case ghNotAuthenticated(details: String)
    case invalidConfiguration(reason: String)
    case invalidRepositoryName(name: String)
    case syncAlreadyInProgress
    case commandFailed(command: String, exitCode: Int32, stderr: String)
    case commandTimedOut(command: String, timeoutSeconds: TimeInterval)
    case sqlDumpFailed(reason: String)
    case sqlRestoreFailed(reason: String)
    case ioError(path: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case .gitNotFound:
            return "Git command-line tool not found. Install Xcode Command Line Tools (`xcode-select --install`)."
        case .sqlite3NotFound:
            return "SQLite3 command-line tool not found on this system."
        case .ghCLINotFound:
            return "GitHub CLI (`gh`) is not installed. Install it via Homebrew (`brew install gh`) and run `gh auth login`, or configure a Git remote URL manually."
        case .ghNotAuthenticated(let details):
            let clean = details.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty {
                return "GitHub CLI (`gh`) is not signed in. Run `gh auth login` in Terminal first."
            }
            return "GitHub CLI (`gh`) is not signed in. Run `gh auth login` in Terminal first. (\(clean))"
        case .invalidConfiguration(let reason):
            return "Invalid Git backup configuration: \(reason)"
        case .invalidRepositoryName(let name):
            return "Invalid GitHub repository name '\(name)'. Use letters, numbers, hyphens, underscores, or periods (e.g. `open-learning-vault`)."
        case .syncAlreadyInProgress:
            return "A vault Git backup is already in progress."
        case .commandFailed(let command, let exitCode, let stderr):
            let trimmed = VaultGitBackupService.redactCredentials(in: stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "Command `\(command)` failed with exit code \(exitCode)."
            }
            return "Command `\(command)` failed (exit \(exitCode)): \(trimmed)"
        case .commandTimedOut(let command, let timeoutSeconds):
            return "Command `\(command)` timed out after \(Int(timeoutSeconds))s."
        case .sqlDumpFailed(let reason):
            return "Failed to create WAL-safe SQLite dump: \(reason)"
        case .sqlRestoreFailed(let reason):
            return "Failed to restore SQLite database from SQL dump: \(reason)"
        case .ioError(let path, let reason):
            return "Vault backup I/O error at \(path): \(reason)"
        }
    }
}

// MARK: - VaultGitBackupService

/// Manages a hardened local Git backup repository directly inside `<vault>` (`~/Documents/OpenLearningVault`):
/// - Enforces `<vault>/.gitignore` so `.cache/`, `.DS_Store`, live SQLite WAL/SHM files, and local config
///   are never committed.
/// - Produces WAL-consistent, deterministic `state/backups/knowledge.sql` snapshots via SQLite Online Backup + `.dump`
///   alongside `notebooks/**` and append-only `state/backups/*.jsonl`.
/// - Performs zero-noise commits, non-interactive `git push`, remote connectivity checks, 1-click private
///   GitHub repository creation via `gh`, and cooperative periodic background sync scheduling.
public actor VaultGitBackupService {
    public static let configFilename = "git-backup-config.json"
    public static let sqlDumpFilename = "knowledge.sql"
    public static let managedGitignoreHeader = "# Managed by Open Learning Notes Vault Git Backup"

    public static let requiredGitignoreEntries: [String] = [
        ".cache/",
        ".DS_Store",
        "**/.DS_Store",
        "state/knowledge.sqlite",
        "state/knowledge.sqlite-wal",
        "state/knowledge.sqlite-shm",
        "state/knowledge.sqlite-journal",
        "state/git-backup-config.json"
    ]

    private static let ignoredTrackedPaths: [String] = [
        ".cache",
        "state/knowledge.sqlite",
        "state/knowledge.sqlite-wal",
        "state/knowledge.sqlite-shm",
        "state/knowledge.sqlite-journal",
        "state/git-backup-config.json"
    ]

    public nonisolated let vaultURL: URL
    public nonisolated let stateDirectoryURL: URL
    public nonisolated let backupsDirectoryURL: URL
    public nonisolated let configFileURL: URL
    public nonisolated let gitignoreURL: URL
    public nonisolated let databaseURL: URL
    public nonisolated let sqlDumpURL: URL

    private let remoteTestTimeoutSeconds: TimeInterval
    private let syncCommandTimeoutSeconds: TimeInterval

    private var config: GitBackupConfig
    private var status: GitBackupStatus
    private var isSyncInProgress: Bool = false
    private var schedulerTask: Task<Void, Never>?

    public init(
        vaultURL: URL,
        remoteTestTimeoutSeconds: TimeInterval = 15,
        syncCommandTimeoutSeconds: TimeInterval = 60
    ) {
        let resolved = vaultURL.resolvingSymlinksInPath().standardizedFileURL
        self.vaultURL = resolved
        self.stateDirectoryURL = resolved.appendingPathComponent("state", isDirectory: true)
        self.backupsDirectoryURL = self.stateDirectoryURL.appendingPathComponent("backups", isDirectory: true)
        self.configFileURL = self.stateDirectoryURL.appendingPathComponent(Self.configFilename, isDirectory: false)
        self.gitignoreURL = resolved.appendingPathComponent(".gitignore", isDirectory: false)
        self.databaseURL = self.stateDirectoryURL.appendingPathComponent("knowledge.sqlite", isDirectory: false)
        self.sqlDumpURL = self.backupsDirectoryURL.appendingPathComponent(Self.sqlDumpFilename, isDirectory: false)
        self.remoteTestTimeoutSeconds = max(1, remoteTestTimeoutSeconds)
        self.syncCommandTimeoutSeconds = max(5, syncCommandTimeoutSeconds)

        let loadedConfig = Self.readConfigFromDisk(at: self.configFileURL) ?? GitBackupConfig()
        self.config = loadedConfig
        let gitInitialized = Self.checkGitDirectoryExists(in: resolved)
        let trimmedRemote = loadedConfig.remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.status = GitBackupStatus(
            state: trimmedRemote.isEmpty ? .unconfigured : .idle,
            lastSyncedAt: nil,
            lastCommitSHA: nil,
            lastCommitMessage: nil,
            lastChangedFileCount: 0,
            nextScheduledSyncAt: nil,
            lastError: nil,
            remoteURL: Self.redactCredentials(in: trimmedRemote),
            isGitInitialized: gitInitialized
        )
    }

    deinit {
        schedulerTask?.cancel()
    }

    // MARK: - Config & Status

    /// Reloads persisted config from `<vault>/state/git-backup-config.json` (or returns defaults if absent).
    public func loadConfig() -> GitBackupConfig {
        if let onDisk = Self.readConfigFromDisk(at: configFileURL) {
            config = onDisk
        }
        return config
    }

    /// Persists `newConfig` locally, initializes Git and configures `origin` whenever `remoteURL` is non-empty,
    /// and returns the updated `GitBackupStatus`.
    @discardableResult
    public func saveConfig(_ newConfig: GitBackupConfig) async throws -> GitBackupStatus {
        let sanitized = try Self.sanitizeConfig(newConfig)
        try ensureBaseDirectories()
        try ensureHardenedGitignore()
        try Self.writeConfigToDisk(sanitized, at: configFileURL)
        config = sanitized
        status.remoteURL = Self.redactCredentials(in: sanitized.remoteURL)

        if !sanitized.remoteURL.isEmpty {
            try await configureRemote(url: sanitized.remoteURL, branch: sanitized.branch)
            if status.state == .unconfigured {
                status.state = .idle
            }
        } else if !isSyncInProgress {
            status.state = .unconfigured
        }

        status.isGitInitialized = Self.checkGitDirectoryExists(in: vaultURL)
        return status
    }

    /// Returns the latest status snapshot (refreshing `isGitInitialized` from disk).
    public func currentStatus() -> GitBackupStatus {
        status.isGitInitialized = Self.checkGitDirectoryExists(in: vaultURL)
        return status
    }

    // MARK: - Hardened .gitignore & Repository Setup

    /// Creates or updates `<vault>/.gitignore` so volatile caches, live SQLite WAL/SHM files,
    /// macOS Finder artifacts, and local backup config are strictly excluded from Git.
    public func ensureHardenedGitignore() throws {
        try ensureBaseDirectories()
        let fm = FileManager.default
        let existingText: String
        if fm.fileExists(atPath: gitignoreURL.path) {
            do {
                existingText = try String(contentsOf: gitignoreURL, encoding: .utf8)
            } catch {
                throw GitBackupError.ioError(path: gitignoreURL.path, reason: error.localizedDescription)
            }
        } else {
            existingText = ""
        }

        let existingLines = Set(
            existingText
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
        )

        let missingEntries = Self.requiredGitignoreEntries.filter { !existingLines.contains($0) }
        guard !missingEntries.isEmpty || !fm.fileExists(atPath: gitignoreURL.path) else {
            return
        }

        var updated: String
        if existingText.isEmpty {
            updated = ([Self.managedGitignoreHeader] + Self.requiredGitignoreEntries).joined(separator: "\n") + "\n"
        } else {
            updated = existingText
            if !updated.hasSuffix("\n") {
                updated.append("\n")
            }
            if !existingLines.contains(Self.managedGitignoreHeader) {
                updated.append("\n\(Self.managedGitignoreHeader)\n")
            }
            updated.append(missingEntries.joined(separator: "\n"))
            updated.append("\n")
        }

        do {
            try Data(updated.utf8).write(to: gitignoreURL, options: .atomic)
        } catch {
            throw GitBackupError.ioError(path: gitignoreURL.path, reason: error.localizedDescription)
        }
    }

    /// Initializes a clean Git repository directly inside `vaultURL`, writes the hardened `.gitignore`,
    /// and ensures repo-local author identity is present if no global Git identity is configured.
    public func ensureGitInitialized(branch: String? = nil) async throws {
        let targetBranch = try Self.sanitizeBranch(branch ?? config.branch)
        try ensureBaseDirectories()
        try ensureHardenedGitignore()

        let gitPath = try Self.resolveGitExecutable()
        if !Self.checkGitDirectoryExists(in: vaultURL) {
            let initResult = try await Self.runProcess(
                executablePath: gitPath,
                arguments: ["init", "-b", targetBranch],
                workingDirectory: vaultURL,
                timeoutSeconds: syncCommandTimeoutSeconds
            )
            if initResult.exitCode != 0 {
                // Fallback for older Git binaries lacking `-b`
                _ = try await runGitChecked(["init"], timeoutSeconds: syncCommandTimeoutSeconds)
                _ = try await runGitChecked(["symbolic-ref", "HEAD", "refs/heads/\(targetBranch)"], timeoutSeconds: syncCommandTimeoutSeconds)
            }
        }

        // Ensure commits never fail on fresh Macs or CI environments without global git user.name/email.
        let nameCheck = try await runGitRaw(["config", "user.name"], timeoutSeconds: remoteTestTimeoutSeconds)
        if nameCheck.exitCode != 0 || nameCheck.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = try await runGitChecked(["config", "--local", "user.name", "Open Learning Notes"], timeoutSeconds: remoteTestTimeoutSeconds)
        }
        let emailCheck = try await runGitRaw(["config", "user.email"], timeoutSeconds: remoteTestTimeoutSeconds)
        if emailCheck.exitCode != 0 || emailCheck.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = try await runGitChecked(["config", "--local", "user.email", "backup@openlearningnotes.local"], timeoutSeconds: remoteTestTimeoutSeconds)
        }

        status.isGitInitialized = true
    }

    /// Configures `origin` remote URL and local target branch, initializing the vault repository if needed.
    public func configureRemote(url: String, branch: String = "main") async throws {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else {
            throw GitBackupError.invalidConfiguration(reason: "Remote URL cannot be empty.")
        }
        let targetBranch = try Self.sanitizeBranch(branch)

        try await ensureGitInitialized(branch: targetBranch)

        let existingOrigin = try await runGitRaw(["remote", "get-url", "origin"], timeoutSeconds: remoteTestTimeoutSeconds)
        if existingOrigin.exitCode == 0 {
            let currentURL = existingOrigin.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            if currentURL != trimmedURL {
                _ = try await runGitChecked(["remote", "set-url", "origin", trimmedURL], timeoutSeconds: remoteTestTimeoutSeconds)
            }
        } else {
            _ = try await runGitChecked(["remote", "add", "origin", trimmedURL], timeoutSeconds: remoteTestTimeoutSeconds)
        }

        // Align active branch name safely whether HEAD is unborn or has commits.
        let currentBranchResult = try await runGitRaw(["symbolic-ref", "--short", "HEAD"], timeoutSeconds: remoteTestTimeoutSeconds)
        let currentBranch = currentBranchResult.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        if currentBranch != targetBranch {
            let hasHeadCommit = try await hasAnyCommit()
            if hasHeadCommit {
                _ = try await runGitChecked(["branch", "-M", targetBranch], timeoutSeconds: remoteTestTimeoutSeconds)
            } else {
                _ = try await runGitChecked(["symbolic-ref", "HEAD", "refs/heads/\(targetBranch)"], timeoutSeconds: remoteTestTimeoutSeconds)
            }
        }

        config.remoteURL = trimmedURL
        config.branch = targetBranch
        try Self.writeConfigToDisk(config, at: configFileURL)
        status.remoteURL = Self.redactCredentials(in: trimmedURL)
        if status.state == .unconfigured {
            status.state = .idle
        }
    }

    /// Runs `git ls-remote` against the configured remote URL with a strict 15-second timeout and
    /// `GIT_TERMINAL_PROMPT=0` to verify reachability and non-interactive authentication.
    public func testRemoteConnection() async throws -> String {
        let remoteURL = config.remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !remoteURL.isEmpty else {
            throw GitBackupError.invalidConfiguration(reason: "Configure a Git remote URL before testing the connection.")
        }

        let gitPath = try Self.resolveGitExecutable()
        let output = try await Self.runProcess(
            executablePath: gitPath,
            arguments: ["ls-remote", "--heads", remoteURL],
            workingDirectory: FileManager.default.fileExists(atPath: vaultURL.path) ? vaultURL : nil,
            timeoutSeconds: remoteTestTimeoutSeconds
        )
        guard output.exitCode == 0 else {
            throw GitBackupError.commandFailed(
                command: "git ls-remote",
                exitCode: output.exitCode,
                stderr: output.stderrString
            )
        }

        let branchCount = output.stdoutString
            .split(whereSeparator: \.isNewline)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .count

        let displayURL = Self.redactCredentials(in: remoteURL)
        if branchCount == 0 {
            return "Connected to \(displayURL) (empty repository ready for initial push)"
        }
        let plural = branchCount == 1 ? "branch" : "branches"
        return "Connected to \(displayURL) (\(branchCount) remote \(plural))"
    }

    /// Creates a new private GitHub repository via `gh` CLI with zero interactive prompts,
    /// configures it as `origin`, persists the updated config, and returns `(remoteURL, webURL)`.
    public func createPrivateGitHubRepo(name: String) async throws -> (remoteURL: String, webURL: String) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidGitHubRepoName(trimmedName) else {
            throw GitBackupError.invalidRepositoryName(name: trimmedName)
        }

        let ghPath = try await Self.resolveGHExecutable()

        let authStatus = try await Self.runProcess(
            executablePath: ghPath,
            arguments: ["auth", "status"],
            workingDirectory: nil,
            timeoutSeconds: remoteTestTimeoutSeconds
        )
        guard authStatus.exitCode == 0 else {
            let details = [authStatus.stderrString, authStatus.stdoutString]
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitBackupError.ghNotAuthenticated(details: details)
        }

        let createResult = try await Self.runProcess(
            executablePath: ghPath,
            arguments: [
                "repo", "create", trimmedName,
                "--private",
                "--description", "Open Learning Notes private vault backup"
            ],
            workingDirectory: nil,
            timeoutSeconds: syncCommandTimeoutSeconds
        )
        guard createResult.exitCode == 0 else {
            throw GitBackupError.commandFailed(
                command: "gh repo create",
                exitCode: createResult.exitCode,
                stderr: createResult.stderrString.isEmpty ? createResult.stdoutString : createResult.stderrString
            )
        }

        // Parse canonical web URL from stdout (e.g. `https://github.com/owner/repo`) or query `gh repo view`.
        var webURL = Self.extractHTTPSURL(from: createResult.stdoutString)
            ?? Self.extractHTTPSURL(from: createResult.stderrString)
        var sshURL: String?

        let lookupTarget = webURL ?? trimmedName
        let viewResult = try await Self.runProcess(
            executablePath: ghPath,
            arguments: ["repo", "view", lookupTarget, "--json", "url,sshUrl"],
            workingDirectory: nil,
            timeoutSeconds: remoteTestTimeoutSeconds
        )
        if viewResult.exitCode == 0,
           let parsed = try? JSONDecoder().decode(GHRepoViewPayload.self, from: viewResult.stdout)
        {
            if let canonicalURL = parsed.url, !canonicalURL.isEmpty {
                webURL = canonicalURL
            }
            if let parsedSSH = parsed.sshUrl, !parsedSSH.isEmpty {
                sshURL = parsedSSH
            }
        }

        guard let resolvedWebURL = webURL, !resolvedWebURL.isEmpty else {
            throw GitBackupError.commandFailed(
                command: "gh repo create",
                exitCode: 1,
                stderr: "Repository was created, but its GitHub URL could not be determined from `gh` output."
            )
        }

        // Respect user's preferred `gh` git protocol (ssh vs https).
        let protocolResult = try await Self.runProcess(
            executablePath: ghPath,
            arguments: ["config", "get", "git_protocol"],
            workingDirectory: nil,
            timeoutSeconds: remoteTestTimeoutSeconds
        )
        let preferredProtocol = protocolResult.stdoutString
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        let remoteURL: String
        if preferredProtocol == "ssh", let sshURL, !sshURL.isEmpty {
            remoteURL = sshURL
        } else if resolvedWebURL.hasSuffix(".git") {
            remoteURL = resolvedWebURL
        } else {
            remoteURL = "\(resolvedWebURL).git"
        }

        let targetBranch = try Self.sanitizeBranch(config.branch)
        try await configureRemote(url: remoteURL, branch: targetBranch)
        config.lastKnownRepoWebURL = resolvedWebURL
        try Self.writeConfigToDisk(config, at: configFileURL)

        return (remoteURL: remoteURL, webURL: resolvedWebURL)
    }

    // MARK: - Sync & WAL-Safe SQLite Dump

    /// Executes a complete, atomic, zero-noise vault backup:
    /// 1. Runs `exportBackup()` (e.g. append-only JSONL backups into `state/backups/`).
    /// 2. Produces a WAL-consistent, deterministic `state/backups/knowledge.sql` dump (when enabled).
    /// 3. Enforces `.gitignore`, stages clean files, creates a commit ONLY when files changed,
    ///    and pushes to `origin/<branch>` if committed or local branch is ahead of remote.
    @discardableResult
    public func syncNow(
        exportBackup: @Sendable () async throws -> Void
    ) async throws -> GitBackupResult {
        guard !isSyncInProgress else {
            throw GitBackupError.syncAlreadyInProgress
        }

        isSyncInProgress = true
        status.state = .syncing
        status.lastError = nil
        defer { isSyncInProgress = false }

        do {
            let targetBranch = try Self.sanitizeBranch(config.branch)
            try await ensureGitInitialized(branch: targetBranch)

            // 1. Export JSONL backups (review_events.jsonl, study_items.jsonl)
            try await exportBackup()

            // 2. WAL-safe deterministic SQL dump of state/knowledge.sqlite -> state/backups/knowledge.sql
            var dumpedSQLBytes = 0
            if config.includeSQLDump {
                dumpedSQLBytes = try await exportWALSafeSQLDump()
            }

            // 3. Re-enforce hardened .gitignore and untrack any accidentally previously-tracked volatile files
            try ensureHardenedGitignore()
            _ = try await runGitRaw(
                ["rm", "--cached", "--ignore-unmatch", "-r", "--"] + Self.ignoredTrackedPaths,
                timeoutSeconds: syncCommandTimeoutSeconds
            )

            // 4. Stage all non-ignored vault files
            _ = try await runGitChecked(["add", "-A"], timeoutSeconds: syncCommandTimeoutSeconds)

            // 5. Inspect porcelain status for zero-noise conditional commit
            let statusOutput = try await runGitChecked(
                ["status", "--porcelain", "-uall"],
                timeoutSeconds: syncCommandTimeoutSeconds
            )
            let changedLines = statusOutput.stdoutString
                .split(whereSeparator: \.isNewline)
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            let changedCount = changedLines.count

            let syncedAt = Date()
            var didCommit = false
            var commitMessage: String?

            if changedCount > 0 {
                let timestamp = Self.iso8601UTCString(syncedAt)
                let fileWord = changedCount == 1 ? "file" : "files"
                let message = "Vault backup: \(changedCount) \(fileWord) changed (\(timestamp))"
                _ = try await runGitChecked(
                    ["-c", "commit.gpgsign=false", "commit", "-m", message],
                    timeoutSeconds: syncCommandTimeoutSeconds
                )
                didCommit = true
                commitMessage = message
            }

            let commitSHA = try await currentHeadSHA()

            // 6. Push to origin/<branch> if configured and either we committed or local is ahead of remote
            var didPush = false
            let remoteURL = config.remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if !remoteURL.isEmpty, commitSHA != nil {
                try await ensureOriginMatches(remoteURL: remoteURL, branch: targetBranch)
                let shouldPush: Bool
                if didCommit {
                    shouldPush = true
                } else {
                    shouldPush = try await isLocalBranchAheadOfRemote()
                }

                if shouldPush {
                    _ = try await runGitChecked(
                        ["push", "-u", "origin", targetBranch],
                        timeoutSeconds: syncCommandTimeoutSeconds
                    )
                    didPush = true
                }
            }

            let summary: String
            if didCommit && didPush {
                let fileWord = changedCount == 1 ? "file" : "files"
                summary = "Committed \(changedCount) \(fileWord) and pushed to origin/\(targetBranch)"
            } else if didCommit {
                let fileWord = changedCount == 1 ? "file" : "files"
                summary = "Committed \(changedCount) \(fileWord) locally (no remote configured)"
            } else if didPush {
                summary = "No new file changes; pushed pending commits to origin/\(targetBranch)"
            } else {
                summary = "Vault already up to date (no changes)"
            }

            status.state = .succeeded
            status.lastSyncedAt = syncedAt
            status.lastCommitSHA = commitSHA
            if let commitMessage {
                status.lastCommitMessage = commitMessage
            }
            status.lastChangedFileCount = changedCount
            status.lastError = nil
            status.remoteURL = Self.redactCredentials(in: remoteURL)
            status.isGitInitialized = true

            return GitBackupResult(
                didCommit: didCommit,
                didPush: didPush,
                commitSHA: commitSHA,
                changedFilesCount: changedCount,
                dumpedSQLBytes: dumpedSQLBytes,
                syncedAt: syncedAt,
                summary: summary
            )
        } catch {
            let safeMessage = Self.redactCredentials(in: error.localizedDescription)
            status.state = .failed
            status.lastError = safeMessage
            status.isGitInitialized = Self.checkGitDirectoryExists(in: vaultURL)
            throw error
        }
    }

    // MARK: - Periodic Background Scheduler

    /// Starts (or restarts) a cooperative Swift concurrency periodic sync loop honoring `config.cadence`.
    /// Automatically skips overlapping syncs and updates `status.nextScheduledSyncAt`.
    public func startScheduler(
        exportBackup: @escaping @Sendable () async throws -> Void
    ) {
        schedulerTask?.cancel()
        schedulerTask = nil

        guard config.isEnabled, let interval = config.cadence.intervalSeconds, interval > 0 else {
            status.nextScheduledSyncAt = nil
            return
        }

        status.nextScheduledSyncAt = Date().addingTimeInterval(interval)

        schedulerTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                guard let sleepSeconds = await self.nextSleepIntervalSeconds() else {
                    break
                }

                do {
                    try await Task.sleep(for: .seconds(sleepSeconds))
                } catch {
                    break
                }

                if Task.isCancelled {
                    break
                }

                await self.performScheduledTick(exportBackup: exportBackup)
            }
        }
    }

    /// Cancels any active periodic sync loop and clears `nextScheduledSyncAt`.
    public func stopScheduler() {
        schedulerTask?.cancel()
        schedulerTask = nil
        status.nextScheduledSyncAt = nil
    }

    private func nextSleepIntervalSeconds() -> TimeInterval? {
        guard config.isEnabled, let interval = config.cadence.intervalSeconds, interval > 0 else {
            status.nextScheduledSyncAt = nil
            return nil
        }
        return interval
    }

    private func performScheduledTick(exportBackup: @escaping @Sendable () async throws -> Void) async {
        guard config.isEnabled, let interval = config.cadence.intervalSeconds, interval > 0 else {
            status.nextScheduledSyncAt = nil
            return
        }
        if !isSyncInProgress {
            _ = try? await syncNow(exportBackup: exportBackup)
        }
        if config.isEnabled, let nextInterval = config.cadence.intervalSeconds, nextInterval > 0 {
            status.nextScheduledSyncAt = Date().addingTimeInterval(nextInterval)
        } else {
            status.nextScheduledSyncAt = nil
        }
    }

    // MARK: - Static Lossless SQLite Restore

    /// Losslessly restores a SQLite database from a `.dump` SQL text file (such as `state/backups/knowledge.sql`)
    /// into `destinationURL` using a temporary staging file, integrity verification, and atomic replacement.
    public static func restoreDatabase(
        fromSQLDumpURL sqlDumpURL: URL,
        toDatabaseURL destinationURL: URL
    ) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: sqlDumpURL.path) else {
            throw GitBackupError.sqlRestoreFailed(reason: "SQL dump file does not exist at \(sqlDumpURL.path)")
        }

        let sqlText: String
        do {
            sqlText = try String(contentsOf: sqlDumpURL, encoding: .utf8)
        } catch {
            throw GitBackupError.sqlRestoreFailed(reason: "Unable to read SQL dump: \(error.localizedDescription)")
        }

        guard !sqlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GitBackupError.sqlRestoreFailed(reason: "SQL dump file is empty.")
        }

        let parentDir = destinationURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        } catch {
            throw GitBackupError.sqlRestoreFailed(reason: "Unable to create destination directory: \(error.localizedDescription)")
        }

        let tempDBURL = parentDir.appendingPathComponent(".oln-restore-\(UUID().uuidString).sqlite", isDirectory: false)
        defer {
            try? fm.removeItem(at: tempDBURL)
            try? fm.removeItem(atPath: tempDBURL.path + "-wal")
            try? fm.removeItem(atPath: tempDBURL.path + "-shm")
        }

        var db: OpaquePointer?
        let openRC = sqlite3_open_v2(
            tempDBURL.path,
            &db,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,
            nil
        )
        guard openRC == SQLITE_OK, let handle = db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 code \(openRC)"
            if let db { sqlite3_close_v2(db) }
            throw GitBackupError.sqlRestoreFailed(reason: msg)
        }

        var closed = false
        defer {
            if !closed {
                sqlite3_close_v2(handle)
            }
        }

        sqlite3_busy_timeout(handle, 5_000)

        var errMsgPtr: UnsafeMutablePointer<CChar>?
        let execRC = sqlite3_exec(handle, sqlText, nil, nil, &errMsgPtr)
        if execRC != SQLITE_OK {
            let message = errMsgPtr.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
            if let errMsgPtr { sqlite3_free(errMsgPtr) }
            throw GitBackupError.sqlRestoreFailed(reason: "SQLite execution failed (code \(execRC)): \(message)")
        }

        // Verify restored DB integrity before swapping it into place.
        let integrity = try querySingleString(db: handle, sql: "PRAGMA integrity_check;")
        guard integrity?.lowercased() == "ok" else {
            throw GitBackupError.sqlRestoreFailed(reason: "Restored database failed integrity_check: \(integrity ?? "unknown")")
        }

        let closeRC = sqlite3_close_v2(handle)
        closed = true
        guard closeRC == SQLITE_OK else {
            throw GitBackupError.sqlRestoreFailed(reason: "Failed to finalize restored database (code \(closeRC)).")
        }

        // Clean any stale WAL/SHM sidecars for destination before replacing.
        try? fm.removeItem(atPath: destinationURL.path + "-wal")
        try? fm.removeItem(atPath: destinationURL.path + "-shm")

        do {
            if fm.fileExists(atPath: destinationURL.path) {
                _ = try fm.replaceItemAt(destinationURL, withItemAt: tempDBURL)
            } else {
                try fm.moveItem(at: tempDBURL, to: destinationURL)
            }
        } catch {
            throw GitBackupError.sqlRestoreFailed(reason: "Failed to move restored database into place: \(error.localizedDescription)")
        }
    }

    // MARK: - Private WAL-Safe SQL Dump Implementation

    private func exportWALSafeSQLDump() async throws -> Int {
        let fm = FileManager.default
        guard fm.fileExists(atPath: databaseURL.path) else {
            return 0
        }

        try ensureBaseDirectories()

        let tempDir = fm.temporaryDirectory.appendingPathComponent("oln-sqldump-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        } catch {
            throw GitBackupError.sqlDumpFailed(reason: "Unable to create temporary snapshot directory: \(error.localizedDescription)")
        }
        defer { try? fm.removeItem(at: tempDir) }

        let snapshotURL = tempDir.appendingPathComponent("snapshot.sqlite", isDirectory: false)

        // Step 1: Create a WAL-consistent hot snapshot via SQLite's online Backup API.
        let userVersion = try Self.createWALSafeHotSnapshot(from: databaseURL, to: snapshotURL)

        // Step 2: Emit deterministic SQL text via `sqlite3 <snapshot> .dump`.
        let sqlite3Path = try Self.resolveSQLite3Executable()
        let dumpOutput = try await Self.runProcess(
            executablePath: sqlite3Path,
            arguments: [snapshotURL.path, ".dump"],
            workingDirectory: nil,
            timeoutSeconds: syncCommandTimeoutSeconds
        )
        guard dumpOutput.exitCode == 0 else {
            throw GitBackupError.sqlDumpFailed(
                reason: dumpOutput.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        var dumpText = dumpOutput.stdoutString
        let trimmedTail = dumpText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTail.isEmpty else {
            throw GitBackupError.sqlDumpFailed(reason: "SQLite .dump produced empty output.")
        }
        if trimmedTail.hasSuffix("ROLLBACK;") {
            throw GitBackupError.sqlDumpFailed(reason: "SQLite .dump reported ROLLBACK due to database error.")
        }

        if !dumpText.hasSuffix("\n") {
            dumpText.append("\n")
        }
        if userVersion > 0 && !dumpText.contains("PRAGMA user_version") {
            dumpText.append("PRAGMA user_version = \(userVersion);\n")
        }

        let dumpData = Data(dumpText.utf8)
        let existingData = try? Data(contentsOf: sqlDumpURL)
        if existingData != dumpData {
            do {
                try dumpData.write(to: sqlDumpURL, options: .atomic)
            } catch {
                throw GitBackupError.sqlDumpFailed(reason: "Unable to atomically write \(sqlDumpURL.path): \(error.localizedDescription)")
            }
        }
        return dumpData.count
    }

    /// Uses SQLite's C Online Backup API (`sqlite3_backup_init`/`sqlite3_backup_step`) to snapshot a live
    /// WAL-mode database into an isolated single-file SQLite database without blocking or corrupting active writers.
    private static func createWALSafeHotSnapshot(from sourceURL: URL, to snapshotURL: URL) throws -> Int {
        var srcDB: OpaquePointer?
        let srcOpenRC = sqlite3_open_v2(sourceURL.path, &srcDB, SQLITE_OPEN_READWRITE, nil)
        guard srcOpenRC == SQLITE_OK, let sourceHandle = srcDB else {
            let msg = srcDB.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 code \(srcOpenRC)"
            if let srcDB { sqlite3_close_v2(srcDB) }
            throw GitBackupError.sqlDumpFailed(reason: "Unable to open source DB: \(msg)")
        }
        defer { sqlite3_close_v2(sourceHandle) }
        sqlite3_busy_timeout(sourceHandle, 5_000)

        var dstDB: OpaquePointer?
        let dstOpenRC = sqlite3_open_v2(
            snapshotURL.path,
            &dstDB,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,
            nil
        )
        guard dstOpenRC == SQLITE_OK, let destHandle = dstDB else {
            let msg = dstDB.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 code \(dstOpenRC)"
            if let dstDB { sqlite3_close_v2(dstDB) }
            throw GitBackupError.sqlDumpFailed(reason: "Unable to create snapshot DB: \(msg)")
        }
        defer { sqlite3_close_v2(destHandle) }

        guard let backup = sqlite3_backup_init(destHandle, "main", sourceHandle, "main") else {
            let msg = String(cString: sqlite3_errmsg(destHandle))
            throw GitBackupError.sqlDumpFailed(reason: "sqlite3_backup_init failed: \(msg)")
        }

        let deadline = Date().addingTimeInterval(15)
        var stepRC: Int32 = SQLITE_OK
        repeat {
            stepRC = sqlite3_backup_step(backup, -1)
            if stepRC == SQLITE_BUSY || stepRC == SQLITE_LOCKED {
                if Date() >= deadline {
                    break
                }
                sqlite3_sleep(25)
            }
        } while stepRC == SQLITE_OK || stepRC == SQLITE_BUSY || stepRC == SQLITE_LOCKED

        let finishRC = sqlite3_backup_finish(backup)
        guard stepRC == SQLITE_DONE, finishRC == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(destHandle))
            throw GitBackupError.sqlDumpFailed(
                reason: "SQLite online backup failed (step=\(stepRC), finish=\(finishRC)): \(msg)"
            )
        }

        let version = try querySingleInt(db: destHandle, sql: "PRAGMA user_version;") ?? 0
        return version
    }

    private static func querySingleInt(db: OpaquePointer, sql: String) throws -> Int? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let statement = stmt else {
            throw GitBackupError.sqlDumpFailed(reason: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        if sqlite3_step(statement) == SQLITE_ROW {
            return Int(sqlite3_column_int(statement, 0))
        }
        return nil
    }

    private static func querySingleString(db: OpaquePointer, sql: String) throws -> String? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let statement = stmt else {
            throw GitBackupError.sqlRestoreFailed(reason: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        if sqlite3_step(statement) == SQLITE_ROW, let cStr = sqlite3_column_text(statement, 0) {
            return String(cString: cStr)
        }
        return nil
    }

    // MARK: - Private Git Helpers

    private func ensureBaseDirectories() throws {
        let fm = FileManager.default
        for dir in [vaultURL, stateDirectoryURL, backupsDirectoryURL] {
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                throw GitBackupError.ioError(path: dir.path, reason: error.localizedDescription)
            }
        }
    }

    private func runGitRaw(_ arguments: [String], timeoutSeconds: TimeInterval) async throws -> ProcessOutput {
        let gitPath = try Self.resolveGitExecutable()
        return try await Self.runProcess(
            executablePath: gitPath,
            arguments: arguments,
            workingDirectory: vaultURL,
            timeoutSeconds: timeoutSeconds
        )
    }

    @discardableResult
    private func runGitChecked(_ arguments: [String], timeoutSeconds: TimeInterval) async throws -> ProcessOutput {
        let output = try await runGitRaw(arguments, timeoutSeconds: timeoutSeconds)
        guard output.exitCode == 0 else {
            let label = "git " + (arguments.first ?? "")
            throw GitBackupError.commandFailed(
                command: label,
                exitCode: output.exitCode,
                stderr: output.stderrString.isEmpty ? output.stdoutString : output.stderrString
            )
        }
        return output
    }

    private func hasAnyCommit() async throws -> Bool {
        let res = try await runGitRaw(["rev-parse", "--verify", "HEAD"], timeoutSeconds: remoteTestTimeoutSeconds)
        return res.exitCode == 0
    }

    private func currentHeadSHA() async throws -> String? {
        let res = try await runGitRaw(["rev-parse", "--verify", "HEAD"], timeoutSeconds: remoteTestTimeoutSeconds)
        guard res.exitCode == 0 else { return nil }
        let sha = res.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return sha.isEmpty ? nil : sha
    }

    private func ensureOriginMatches(remoteURL: String, branch: String) async throws {
        let existingOrigin = try await runGitRaw(["remote", "get-url", "origin"], timeoutSeconds: remoteTestTimeoutSeconds)
        if existingOrigin.exitCode == 0 {
            let current = existingOrigin.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            if current != remoteURL {
                _ = try await runGitChecked(["remote", "set-url", "origin", remoteURL], timeoutSeconds: remoteTestTimeoutSeconds)
            }
        } else {
            _ = try await runGitChecked(["remote", "add", "origin", remoteURL], timeoutSeconds: remoteTestTimeoutSeconds)
        }

        let currentBranch = (try await runGitRaw(["symbolic-ref", "--short", "HEAD"], timeoutSeconds: remoteTestTimeoutSeconds))
            .stdoutString
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if currentBranch != branch {
            if try await hasAnyCommit() {
                _ = try await runGitChecked(["branch", "-M", branch], timeoutSeconds: remoteTestTimeoutSeconds)
            } else {
                _ = try await runGitChecked(["symbolic-ref", "HEAD", "refs/heads/\(branch)"], timeoutSeconds: remoteTestTimeoutSeconds)
            }
        }
    }

    private func isLocalBranchAheadOfRemote() async throws -> Bool {
        let upstream = try await runGitRaw(
            ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"],
            timeoutSeconds: remoteTestTimeoutSeconds
        )
        // If no upstream tracking branch is configured yet, we should push so the remote receives HEAD.
        guard upstream.exitCode == 0 else {
            return true
        }
        let ahead = try await runGitRaw(
            ["rev-list", "--count", "@{u}..HEAD"],
            timeoutSeconds: remoteTestTimeoutSeconds
        )
        guard ahead.exitCode == 0 else {
            return true
        }
        let count = Int(ahead.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        return count > 0
    }

    // MARK: - Config Serialization & Sanitization

    private static func checkGitDirectoryExists(in vaultURL: URL) -> Bool {
        let dotGitURL = vaultURL.appendingPathComponent(".git", isDirectory: true)
        return FileManager.default.fileExists(atPath: dotGitURL.path)
    }

    private static func readConfigFromDisk(at url: URL) -> GitBackupConfig? {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url)
        else { return nil }
        let decoder = JSONDecoder()
        return try? decoder.decode(GitBackupConfig.self, from: data)
    }

    private static func writeConfigToDisk(_ config: GitBackupConfig, at url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data: Data
        do {
            data = try encoder.encode(config)
        } catch {
            throw GitBackupError.ioError(path: url.path, reason: "Failed to encode GitBackupConfig: \(error.localizedDescription)")
        }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw GitBackupError.ioError(path: url.path, reason: error.localizedDescription)
        }
    }

    private static func sanitizeConfig(_ config: GitBackupConfig) throws -> GitBackupConfig {
        var copy = config
        copy.remoteURL = config.remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.branch = try sanitizeBranch(config.branch)
        if let web = config.lastKnownRepoWebURL?.trimmingCharacters(in: .whitespacesAndNewlines) {
            copy.lastKnownRepoWebURL = web.isEmpty ? nil : web
        }
        return copy
    }

    private static func sanitizeBranch(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = trimmed.isEmpty ? "main" : trimmed
        if candidate.hasPrefix("-")
            || candidate.contains("..")
            || candidate.rangeOfCharacter(from: .whitespacesAndNewlines) != nil
            || candidate.contains("~")
            || candidate.contains("^")
            || candidate.contains(":")
            || candidate.contains("\\")
        {
            throw GitBackupError.invalidConfiguration(reason: "Invalid Git branch name '\(candidate)'.")
        }
        return candidate
    }

    private static func isValidGitHubRepoName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 100, !name.hasPrefix("-"), !name.hasPrefix("/") else {
            return false
        }
        let segments = name.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count == 1 || segments.count == 2 else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        for segment in segments {
            guard !segment.isEmpty, !segment.hasPrefix("-"), segment != ".", segment != ".." else {
                return false
            }
            if segment.unicodeScalars.contains(where: { !allowed.contains($0) }) {
                return false
            }
        }
        return true
    }

    private static func extractHTTPSURL(from text: String) -> String? {
        for token in text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }) {
            let candidate = String(token).trimmingCharacters(in: CharacterSet(charactersIn: "\"'<>.,;()[]"))
            if candidate.hasPrefix("https://github.com/") || candidate.hasPrefix("http://github.com/") {
                return candidate
            }
        }
        return nil
    }

    static func redactCredentials(in text: String) -> String {
        guard text.contains("://"), text.contains("@") else { return text }
        guard let regex = try? NSRegularExpression(pattern: "(https?|ssh)://[^/@\\s]+@") else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "$1://***@")
    }

    private static func iso8601UTCString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    // MARK: - Executable Resolution & Non-Blocking Bounded Subprocess Runner

    private struct GHRepoViewPayload: Decodable {
        let url: String?
        let sshUrl: String?
    }

    private struct ProcessOutput: Sendable {
        let exitCode: Int32
        let stdout: Data
        let stderr: Data

        var stdoutString: String {
            String(decoding: stdout, as: UTF8.self)
        }

        var stderrString: String {
            String(decoding: stderr, as: UTF8.self)
        }
    }

    private static func resolveGitExecutable() throws -> String {
        let candidates = [
            "/usr/bin/git",
            "/opt/homebrew/bin/git",
            "/usr/local/bin/git"
        ] + pathCandidates(for: "git")

        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        throw GitBackupError.gitNotFound
    }

    private static func resolveSQLite3Executable() throws -> String {
        let candidates = [
            "/usr/bin/sqlite3",
            "/opt/homebrew/opt/sqlite/bin/sqlite3",
            "/opt/homebrew/bin/sqlite3",
            "/usr/local/bin/sqlite3"
        ] + pathCandidates(for: "sqlite3")

        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        throw GitBackupError.sqlite3NotFound
    }

    private static func resolveGHExecutable() async throws -> String {
        let homeBin = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin/gh").path
        let candidates = [
            "/opt/homebrew/bin/gh",
            "/usr/local/bin/gh",
            "/usr/bin/gh",
            homeBin
        ] + pathCandidates(for: "gh")

        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }

        // Fallback to login shell PATH (handles GUI .app launches with stripped PATH)
        if FileManager.default.isExecutableFile(atPath: "/bin/zsh"),
           let lookup = try? await runProcess(
               executablePath: "/bin/zsh",
               arguments: ["-lc", "command -v gh"],
               workingDirectory: nil,
               timeoutSeconds: 5
           ),
           lookup.exitCode == 0
        {
            let resolved = lookup.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            if !resolved.isEmpty, FileManager.default.isExecutableFile(atPath: resolved) {
                return resolved
            }
        }

        throw GitBackupError.ghCLINotFound
    }

    private static func pathCandidates(for binaryName: String) -> [String] {
        guard let rawPath = ProcessInfo.processInfo.environment["PATH"] else { return [] }
        return rawPath
            .split(separator: ":")
            .map { URL(fileURLWithPath: String($0)).appendingPathComponent(binaryName).path }
    }

    private static func makeSubprocessEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let standardPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let existing = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        var merged: [String] = []
        for entry in existing + standardPaths where !entry.isEmpty && !merged.contains(entry) {
            merged.append(entry)
        }
        env["PATH"] = merged.joined(separator: ":")
        // Strictly non-interactive Git & GitHub CLI execution
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GCM_INTERACTIVE"] = "never"
        env["SSH_ASKPASS_REQUIRE"] = "never"
        env["GH_PROMPT_DISABLED"] = "1"
        env["LC_ALL"] = "C"
        return env
    }

    /// Thread-safe handle coordinating a single `Process` run with bounded timeout and Swift Task cancellation.
    private final class SubprocessCoordinator: @unchecked Sendable {
        private struct State: Sendable {
            var completed: Bool = false
            var continuation: CheckedContinuation<ProcessOutput, Error>?
            var timeoutTask: Task<Void, Never>?
        }

        let process: Process
        let commandLabel: String
        private let lock = OSAllocatedUnfairLock(initialState: State())

        init(process: Process, commandLabel: String) {
            self.process = process
            self.commandLabel = commandLabel
        }

        func install(
            continuation: CheckedContinuation<ProcessOutput, Error>,
            timeoutTask: Task<Void, Never>
        ) -> Bool {
            lock.withLock { state in
                if state.completed {
                    timeoutTask.cancel()
                    return false
                }
                state.continuation = continuation
                state.timeoutTask = timeoutTask
                return true
            }
        }

        func complete(with result: Result<ProcessOutput, Error>) {
            let cont: CheckedContinuation<ProcessOutput, Error>? = lock.withLock { state in
                guard !state.completed else { return nil }
                state.completed = true
                state.timeoutTask?.cancel()
                state.timeoutTask = nil
                let c = state.continuation
                state.continuation = nil
                return c
            }
            cont?.resume(with: result)
        }

        func terminateProcessTree() {
            guard process.isRunning else { return }
            let pid = process.processIdentifier
            process.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(400)) {
                if pid > 0, kill(pid, 0) == 0 {
                    _ = kill(pid, SIGKILL)
                }
            }
        }
    }

    private static func runProcess(
        executablePath: String,
        arguments: [String],
        workingDirectory: URL?,
        timeoutSeconds: TimeInterval
    ) async throws -> ProcessOutput {
        try Task.checkCancellation()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        if let workingDirectory {
            process.currentDirectoryURL = workingDirectory
        }
        process.environment = makeSubprocessEnvironment()
        process.standardInput = FileHandle.nullDevice

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let binaryName = URL(fileURLWithPath: executablePath).lastPathComponent
        let commandLabel = arguments.first.map { "\(binaryName) \($0)" } ?? binaryName
        let coordinator = SubprocessCoordinator(process: process, commandLabel: commandLabel)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ProcessOutput, Error>) in
                let timeoutTask = Task<Void, Never> {
                    try? await Task.sleep(for: .seconds(timeoutSeconds))
                    guard !Task.isCancelled else { return }
                    coordinator.terminateProcessTree()
                    coordinator.complete(
                        with: .failure(
                            GitBackupError.commandTimedOut(
                                command: commandLabel,
                                timeoutSeconds: timeoutSeconds
                            )
                        )
                    )
                }

                guard coordinator.install(continuation: continuation, timeoutTask: timeoutTask) else {
                    continuation.resume(throwing: CancellationError())
                    return
                }

                let drainQueue = DispatchQueue.global(qos: .utility)
                let drainGroup = DispatchGroup()
                let stdoutBox = OSAllocatedUnfairLock(initialState: Data())
                let stderrBox = OSAllocatedUnfairLock(initialState: Data())

                drainGroup.enter()
                drainQueue.async {
                    let data = (try? stdoutPipe.fileHandleForReading.readToEnd()) ?? Data()
                    stdoutBox.withLock { $0 = data }
                    drainGroup.leave()
                }

                drainGroup.enter()
                drainQueue.async {
                    let data = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
                    stderrBox.withLock { $0 = data }
                    drainGroup.leave()
                }

                process.terminationHandler = { terminatedProcess in
                    let exitCode = terminatedProcess.terminationStatus
                    drainGroup.notify(queue: drainQueue) {
                        let outData = stdoutBox.withLock { $0 }
                        let errData = stderrBox.withLock { $0 }
                        coordinator.complete(
                            with: .success(
                                ProcessOutput(
                                    exitCode: exitCode,
                                    stdout: outData,
                                    stderr: errData
                                )
                            )
                        )
                    }
                }

                do {
                    try process.run()
                } catch {
                    try? stdoutPipe.fileHandleForWriting.close()
                    try? stderrPipe.fileHandleForWriting.close()
                    coordinator.complete(
                        with: .failure(
                            GitBackupError.ioError(path: executablePath, reason: error.localizedDescription)
                        )
                    )
                }
            }
        } onCancel: {
            coordinator.terminateProcessTree()
            coordinator.complete(with: .failure(CancellationError()))
        }
    }
}
