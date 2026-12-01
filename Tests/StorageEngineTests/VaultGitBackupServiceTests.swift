import CoreModels
import Foundation
import StorageEngine
import Testing

@Suite("VaultGitBackupService Offline Bare-Remote Sync, Hardened .gitignore & Lossless WAL SQL Restore")
struct VaultGitBackupServiceTests {
    // MARK: - Test Helpers

    private func makeTempDirectory(prefix: String = "oln-gitsync-test") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeBareRemoteRepo(in parentDir: URL, name: String = "remote.git") throws -> URL {
        let remoteURL = parentDir.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: remoteURL, withIntermediateDirectories: true)
        _ = try runGit(["init", "--bare", remoteURL.path], in: parentDir)
        return remoteURL
    }

    @discardableResult
    private func runGit(_ arguments: [String], in directory: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = env

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice

        try process.run()
        let outData = stdout.fileHandleForReading.readDataToEndOfFile()
        let errData = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let outText = String(decoding: outData, as: UTF8.self)
        let errText = String(decoding: errData, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw GitBackupError.commandFailed(
                command: "git \(arguments.joined(separator: " "))",
                exitCode: process.terminationStatus,
                stderr: errText
            )
        }
        return outText
    }

    private struct SeededVaultFixture {
        let vaultManager: MarkdownVaultManager
        let store: SQLiteKnowledgeStore
        let notebook: Notebook
        let source: Source
        let note: Note
        let concept: Concept
        let studyItem: StudyItem
        let reviewEvent: ReviewEvent
        let noteURL: URL
    }

    /// Populates a live WAL-mode `SQLiteKnowledgeStore` (kept open!) and canonical Markdown files
    /// plus disposable `.cache/search-index.sqlite` and `.DS_Store` noise files.
    private func seedVault(at vaultURL: URL) async throws -> SeededVaultFixture {
        let manager = MarkdownVaultManager(vaultRootURL: vaultURL)
        try manager.ensureVaultStructure()

        let store = try SQLiteKnowledgeStore(vaultRootURL: vaultURL)
        #expect(try await store.journalMode() == "wal")

        let baseDate = Date(timeIntervalSince1970: 1_760_100_000)
        let notebook = Notebook(
            slug: "distributed-systems",
            title: "Distributed Systems",
            summary: "Raft, Paxos, and replication invariants.",
            iconName: "network",
            accentColorHex: "#3B82F6",
            vaultRelPath: "notebooks/distributed-systems",
            defaultTargetRetention: 0.90,
            dailyNewCardLimit: 15,
            strictGroundingMode: .allSources,
            includeUserNotesInRAG: false,
            createdAt: baseDate,
            updatedAt: baseDate
        )
        try await store.createNotebook(notebook)
        _ = try manager.writeNotebookConfig(for: notebook)

        let source = Source(
            notebookID: notebook.id,
            canonicalURL: "https://raft.github.io/raft.pdf",
            title: "In Search of an Understandable Consensus Algorithm",
            sourceType: .pdf,
            trustTier: .pinnedAuthoritative,
            versionMode: .rollingLatest,
            status: .active,
            isSelectedForQA: true,
            extractionTier: .tier0MarkdownNative,
            createdAt: baseDate,
            updatedAt: baseDate
        )
        try await store.upsertSource(source)

        let noteRelPath = "notebooks/distributed-systems/notes/raft-leader-election.md"
        let noteURL = vaultURL.appendingPathComponent(noteRelPath)
        try FileManager.default.createDirectory(
            at: noteURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let initialMarkdown = """
        # Raft Leader Election

        Raft divides time into monotonically increasing terms and requires a majority quorum.
        """
        try Data(initialMarkdown.utf8).write(to: noteURL, options: .atomic)

        let concept = Concept(
            notebookID: notebook.id,
            slug: "raft-leader-election",
            canonicalName: "Raft Leader Election",
            aliases: ["Leader Election"],
            summary: "Majority quorum voting with randomized election timeouts.",
            status: .verified,
            updatedAt: baseDate
        )
        try await store.upsertConcept(concept)

        let note = Note(
            notebookID: notebook.id,
            fileRelPath: noteRelPath,
            title: "Raft Leader Election",
            noteType: .concept,
            conceptIDs: [concept.id],
            bodySHA256: "sha-initial",
            stalenessStatus: .fresh,
            isStarred: true,
            createdAt: baseDate,
            updatedAt: baseDate
        )
        try await store.upsertNote(note)

        let studyItem = StudyItem(
            notebookID: notebook.id,
            itemType: .shortAnswer,
            bloomLevel: .understand,
            enrollmentStatus: .active,
            stalenessStatus: .fresh,
            promptMarkdown: "Why does Raft use randomized election timeouts?",
            answerMarkdown: "To prevent split votes from repeating indefinitely.",
            conceptIDs: [concept.id],
            fsrs: FSRSState(
                state: .review,
                difficulty: 4.5,
                stability: 12.0,
                dueAt: baseDate.addingTimeInterval(86_400),
                lastReviewAt: baseDate,
                reps: 3,
                lapses: 0,
                elapsedDays: 4.0,
                scheduledDays: 12.0
            ),
            createdAt: baseDate,
            updatedAt: baseDate
        )
        try await store.upsertStudyItem(studyItem)

        let reviewEvent = ReviewEvent(
            studyItemID: studyItem.id,
            notebookID: notebook.id,
            reviewedAt: baseDate,
            deviceID: "test-mac",
            reviewOrigin: .macDailyQueue,
            rating: .good,
            preConfidence: 0.75,
            durationMs: 2_100,
            fsrsStabilityBefore: 5.0,
            fsrsStabilityAfter: 12.0,
            fsrsDifficultyBefore: 4.7,
            fsrsDifficultyAfter: 4.5
        )
        _ = try await store.appendReviewEvent(reviewEvent)

        // Create disposable / volatile files that MUST NEVER be committed to Git
        let cacheSearchDB = manager.cacheRootURL.appendingPathComponent("search-index.sqlite")
        try Data("DISPOSABLE-VECTOR-CACHE".utf8).write(to: cacheSearchDB, options: .atomic)
        let dsStore = vaultURL.appendingPathComponent(".DS_Store")
        try Data([0x00, 0x01, 0x02]).write(to: dsStore, options: .atomic)

        return SeededVaultFixture(
            vaultManager: manager,
            store: store,
            notebook: notebook,
            source: source,
            note: note,
            concept: concept,
            studyItem: studyItem,
            reviewEvent: reviewEvent,
            noteURL: noteURL
        )
    }

    // MARK: - Tests

    @Test("End-to-end sync commits notebooks, JSONL backups, and WAL-safe SQL dump while blocking .cache and live SQLite WAL files")
    func endToEndSyncGitignoreNoOpAndIncrementalDiff() async throws {
        let rootDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let vaultURL = rootDir.appendingPathComponent("vault", isDirectory: true)
        let bareRemoteURL = try makeBareRemoteRepo(in: rootDir)
        let fixture = try await seedVault(at: vaultURL)
        defer { Task { await fixture.store.close() } }

        // Keep WAL file present on disk by leaving `fixture.store` open!
        let dbPath = vaultURL.appendingPathComponent("state/knowledge.sqlite").path
        #expect(FileManager.default.fileExists(atPath: dbPath))

        let service = VaultGitBackupService(vaultURL: vaultURL)
        let savedStatus = try await service.saveConfig(
            GitBackupConfig(
                isEnabled: true,
                remoteURL: bareRemoteURL.path,
                branch: "main",
                cadence: .hourly,
                includeSQLDump: true
            )
        )
        #expect(savedStatus.isGitInitialized == true)
        #expect(savedStatus.state == .idle)

        // Test remote connectivity before initial push (empty bare remote)
        let connectMessage = try await service.testRemoteConnection()
        #expect(connectMessage.contains("Connected"))

        // 1. First syncNow: commits & pushes clean snapshot
        let firstResult = try await service.syncNow {
            _ = try await fixture.store.exportJSONLBackupWithSummary(to: fixture.vaultManager.backupsRootURL)
        }
        #expect(firstResult.didCommit == true)
        #expect(firstResult.didPush == true)
        #expect(firstResult.changedFilesCount > 0)
        #expect(firstResult.dumpedSQLBytes > 0)
        let firstSHA = try #require(firstResult.commitSHA)
        #expect(firstSHA.count >= 7)

        // Inspect files pushed to the bare remote!
        let remoteFilesOutput = try runGit(["ls-tree", "-r", "--name-only", "main"], in: bareRemoteURL)
        let remoteFiles = Set(
            remoteFilesOutput
                .split(whereSeparator: \.isNewline)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
        )

        // Clean tracked snapshot contents MUST be present on bare remote:
        #expect(remoteFiles.contains(".gitignore"))
        #expect(remoteFiles.contains("notebooks/distributed-systems/notebook.toml"))
        #expect(remoteFiles.contains("notebooks/distributed-systems/notes/raft-leader-election.md"))
        #expect(remoteFiles.contains("state/backups/review_events.jsonl"))
        #expect(remoteFiles.contains("state/backups/study_items.jsonl"))
        #expect(remoteFiles.contains("state/backups/knowledge.sql"))

        // Volatile / private / disposable files MUST NEVER be committed:
        #expect(!remoteFiles.contains(".cache/search-index.sqlite"))
        #expect(!remoteFiles.contains(".cache/.gitignore"))
        #expect(!remoteFiles.contains(".DS_Store"))
        #expect(!remoteFiles.contains("state/knowledge.sqlite"))
        #expect(!remoteFiles.contains("state/knowledge.sqlite-wal"))
        #expect(!remoteFiles.contains("state/knowledge.sqlite-shm"))
        #expect(!remoteFiles.contains("state/git-backup-config.json"))
        #expect(remoteFiles.allSatisfy { !$0.hasPrefix(".cache/") })

        // 2. Second syncNow with no changes MUST be a clean zero-noise no-op
        let secondResult = try await service.syncNow {
            _ = try await fixture.store.exportJSONLBackupWithSummary(to: fixture.vaultManager.backupsRootURL)
        }
        #expect(secondResult.didCommit == false)
        #expect(secondResult.didPush == false)
        #expect(secondResult.changedFilesCount == 0)
        #expect(secondResult.commitSHA == firstSHA)

        let countAfterNoOp = try runGit(["rev-list", "--count", "main"], in: bareRemoteURL)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(countAfterNoOp == "1")

        // 3. Edit a note on disk and syncNow -> commits & pushes an incremental diff cleanly
        let editedMarkdown = """
        # Raft Leader Election

        Raft divides time into monotonically increasing terms and requires a majority quorum.

        ## Split Vote Mitigation
        Randomized election timeouts (150ms-300ms) break symmetry rapidly.
        """
        try Data(editedMarkdown.utf8).write(to: fixture.noteURL, options: .atomic)

        let thirdResult = try await service.syncNow {
            _ = try await fixture.store.exportJSONLBackupWithSummary(to: fixture.vaultManager.backupsRootURL)
        }
        #expect(thirdResult.didCommit == true)
        #expect(thirdResult.didPush == true)
        #expect(thirdResult.changedFilesCount == 1)
        let thirdSHA = try #require(thirdResult.commitSHA)
        #expect(thirdSHA != firstSHA)

        let countAfterEdit = try runGit(["rev-list", "--count", "main"], in: bareRemoteURL)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(countAfterEdit == "2")

        let pushedNoteContent = try runGit(
            ["show", "main:notebooks/distributed-systems/notes/raft-leader-election.md"],
            in: bareRemoteURL
        )
        #expect(pushedNoteContent.contains("Split Vote Mitigation"))

        let statusAfterEdit = await service.currentStatus()
        #expect(statusAfterEdit.state == .succeeded)
        #expect(statusAfterEdit.lastCommitSHA == thirdSHA)
        #expect(statusAfterEdit.lastChangedFileCount == 1)
        #expect(statusAfterEdit.lastError == nil)

        await fixture.store.close()
    }

    @Test("Lossless restoreDatabase(fromSQLDumpURL:toDatabaseURL:) restores every canonical row and schema user_version")
    func losslessSQLDumpAndRestoreFromLiveWALDatabase() async throws {
        let rootDir = try makeTempDirectory(prefix: "oln-restore-test")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let vaultURL = rootDir.appendingPathComponent("vault", isDirectory: true)
        let bareRemoteURL = try makeBareRemoteRepo(in: rootDir)
        let fixture = try await seedVault(at: vaultURL)

        let service = VaultGitBackupService(vaultURL: vaultURL)
        try await service.configureRemote(url: bareRemoteURL.path, branch: "main")

        // Dump while `fixture.store` is STILL OPEN in WAL mode!
        let syncResult = try await service.syncNow {
            _ = try await fixture.store.exportJSONLBackupWithSummary(to: fixture.vaultManager.backupsRootURL)
        }
        #expect(syncResult.dumpedSQLBytes > 0)

        // Extract `state/backups/knowledge.sql` straight from the bare Git remote to prove round-trip durability!
        let remoteDumpSQL = try runGit(["show", "main:state/backups/knowledge.sql"], in: bareRemoteURL)
        let downloadedDumpURL = rootDir.appendingPathComponent("downloaded-knowledge.sql")
        try Data(remoteDumpSQL.utf8).write(to: downloadedDumpURL, options: .atomic)

        let restoredDBURL = rootDir.appendingPathComponent("restored/knowledge.sqlite")
        try VaultGitBackupService.restoreDatabase(
            fromSQLDumpURL: downloadedDumpURL,
            toDatabaseURL: restoredDBURL
        )

        let restoredStore = try SQLiteKnowledgeStore(databaseURL: restoredDBURL)
        defer { Task { await restoredStore.close() } }

        #expect(try await restoredStore.schemaVersion() == SQLiteKnowledgeStore.currentSchemaVersion)
        #expect(try await restoredStore.fetchNotebook(id: fixture.notebook.id) == fixture.notebook)
        #expect(try await restoredStore.fetchSource(id: fixture.source.id) == fixture.source)
        #expect(try await restoredStore.fetchNote(id: fixture.note.id) == fixture.note)
        #expect(try await restoredStore.fetchConcept(id: fixture.concept.id) == fixture.concept)
        #expect(try await restoredStore.fetchStudyItem(id: fixture.studyItem.id) == fixture.studyItem)
        #expect(try await restoredStore.listReviewEvents(notebookID: fixture.notebook.id, since: nil) == [fixture.reviewEvent])

        await fixture.store.close()
        await restoredStore.close()
    }

    @Test("Clean working tree still pushes pending local commits when local branch is ahead of remote")
    func cleanWorkingTreePushesWhenAheadOfRemote() async throws {
        let rootDir = try makeTempDirectory(prefix: "oln-ahead-test")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let vaultURL = rootDir.appendingPathComponent("vault", isDirectory: true)
        let bareRemoteURL = try makeBareRemoteRepo(in: rootDir)
        let fixture = try await seedVault(at: vaultURL)

        let service = VaultGitBackupService(vaultURL: vaultURL)

        // 1. Commit locally BEFORE configuring any remote
        let localOnly = try await service.syncNow {
            _ = try await fixture.store.exportJSONLBackupWithSummary(to: fixture.vaultManager.backupsRootURL)
        }
        #expect(localOnly.didCommit == true)
        #expect(localOnly.didPush == false)

        // 2. Attach bare remote and sync with zero file changes -> must NOT commit, MUST push!
        try await service.configureRemote(url: bareRemoteURL.path, branch: "main")
        let pushPending = try await service.syncNow {
            _ = try await fixture.store.exportJSONLBackupWithSummary(to: fixture.vaultManager.backupsRootURL)
        }
        #expect(pushPending.didCommit == false)
        #expect(pushPending.didPush == true)
        #expect(pushPending.commitSHA == localOnly.commitSHA)

        let remoteCount = try runGit(["rev-list", "--count", "main"], in: bareRemoteURL)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(remoteCount == "1")

        await fixture.store.close()
    }

    @Test("Config persistence, custom .gitignore preservation, and scheduler start/stop lifecycle")
    func configPersistenceGitignorePreservationAndSchedulerLifecycle() async throws {
        let rootDir = try makeTempDirectory(prefix: "oln-config-test")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let vaultURL = rootDir.appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vaultURL, withIntermediateDirectories: true)

        // Pre-populate a custom user .gitignore rule and confirm it is preserved
        let customIgnore = "# User custom rule\n*.tmp\n"
        try Data(customIgnore.utf8).write(to: vaultURL.appendingPathComponent(".gitignore"))

        let bareRemoteURL = try makeBareRemoteRepo(in: rootDir)
        let service = VaultGitBackupService(vaultURL: vaultURL)

        let desiredConfig = GitBackupConfig(
            isEnabled: true,
            remoteURL: bareRemoteURL.path,
            branch: "backup-main",
            cadence: .every15Minutes,
            includeSQLDump: true,
            lastKnownRepoWebURL: "https://github.com/example/private-vault"
        )
        _ = try await service.saveConfig(desiredConfig)

        // Verify custom rule AND hardened rules coexist in .gitignore
        let gitignoreContents = try String(contentsOf: vaultURL.appendingPathComponent(".gitignore"), encoding: .utf8)
        #expect(gitignoreContents.contains("*.tmp"))
        for required in VaultGitBackupService.requiredGitignoreEntries {
            #expect(gitignoreContents.contains(required))
        }

        // Verify persistence reloads cleanly in a new service instance
        let reloadedService = VaultGitBackupService(vaultURL: vaultURL)
        let reloadedConfig = await reloadedService.loadConfig()
        #expect(reloadedConfig == desiredConfig)

        // Verify scheduler populates and clears nextScheduledSyncAt cleanly
        await reloadedService.startScheduler(exportBackup: {})
        let runningStatus = await reloadedService.currentStatus()
        #expect(runningStatus.nextScheduledSyncAt != nil)

        await reloadedService.stopScheduler()
        let stoppedStatus = await reloadedService.currentStatus()
        #expect(stoppedStatus.nextScheduledSyncAt == nil)

        // Manual cadence never schedules a future automatic tick
        var manualConfig = desiredConfig
        manualConfig.cadence = .manual
        _ = try await reloadedService.saveConfig(manualConfig)
        await reloadedService.startScheduler(exportBackup: {})
        let manualStatus = await reloadedService.currentStatus()
        #expect(manualStatus.nextScheduledSyncAt == nil)
    }

    @Test("GitBackupCadence metadata and invalid remote error handling")
    func cadenceMetadataAndRemoteErrorHandling() async throws {
        #expect(GitBackupCadence.manual.intervalSeconds == nil)
        #expect(GitBackupCadence.every15Minutes.intervalSeconds == 900)
        #expect(GitBackupCadence.hourly.intervalSeconds == 3600)
        #expect(GitBackupCadence.every6Hours.intervalSeconds == 21600)
        for cadence in GitBackupCadence.allCases {
            #expect(!cadence.displayName.isEmpty)
        }

        let rootDir = try makeTempDirectory(prefix: "oln-err-test")
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let vaultURL = rootDir.appendingPathComponent("vault", isDirectory: true)

        let service = VaultGitBackupService(vaultURL: vaultURL, remoteTestTimeoutSeconds: 5)
        try await service.configureRemote(url: rootDir.appendingPathComponent("does-not-exist.git").path, branch: "main")

        await #expect(throws: GitBackupError.self) {
            _ = try await service.testRemoteConnection()
        }
    }
}
