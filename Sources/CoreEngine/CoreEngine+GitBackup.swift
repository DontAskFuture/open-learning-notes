import Foundation
import StorageEngine

// MARK: - Module-Internal Service Registry

/// Keyed registry holding one `VaultGitBackupService` actor per canonical vault path so
/// `OpenLearningCoreEngine` can expose Git auto-sync APIs from an extension without mutating
/// stored actor properties.
actor GitBackupServiceRegistry {
    static let shared = GitBackupServiceRegistry()

    private var servicesByVaultPath: [String: VaultGitBackupService] = [:]

    func service(for vaultURL: URL) -> VaultGitBackupService {
        let canonicalURL = vaultURL.resolvingSymlinksInPath().standardizedFileURL
        let key = canonicalURL.path
        if let existing = servicesByVaultPath[key] {
            return existing
        }
        let created = VaultGitBackupService(vaultURL: canonicalURL)
        servicesByVaultPath[key] = created
        return created
    }

    func removeService(for vaultURL: URL) -> VaultGitBackupService? {
        let key = vaultURL.resolvingSymlinksInPath().standardizedFileURL.path
        return servicesByVaultPath.removeValue(forKey: key)
    }
}

// MARK: - OpenLearningCoreEngine Git Auto-Sync & Vault Backup APIs

extension OpenLearningCoreEngine {
    /// Loads the persisted `<vault>/state/git-backup-config.json` configuration (or defaults if unconfigured).
    public func loadGitBackupConfig() async -> GitBackupConfig {
        let service = await gitBackupService()
        return await service.loadConfig()
    }

    /// Persists `config`, configures the `origin` Git remote when `remoteURL` is non-empty,
    /// automatically starts or stops the periodic background scheduler, and returns the latest status.
    public func updateGitBackupConfig(_ config: GitBackupConfig) async throws -> GitBackupStatus {
        let service = await gitBackupService()
        _ = try await service.saveConfig(config)
        let saved = await service.loadConfig()
        if saved.isEnabled && saved.cadence.intervalSeconds != nil {
            await service.startScheduler(exportBackup: makeScheduledGitBackupExporter())
        } else {
            await service.stopScheduler()
        }
        return await service.currentStatus()
    }

    /// Returns the latest observable `GitBackupStatus` snapshot for this vault.
    public func fetchGitBackupStatus() async -> GitBackupStatus {
        let service = await gitBackupService()
        return await service.currentStatus()
    }

    /// Runs an immediate vault backup: exports append-only JSONL backups (`review_events.jsonl`, `study_items.jsonl`),
    /// produces a WAL-safe deterministic `state/backups/knowledge.sql` dump, commits any changes with zero noise,
    /// and pushes to the configured remote.
    @discardableResult
    public func runGitBackupNow() async throws -> GitBackupResult {
        let service = await gitBackupService()
        return try await service.syncNow {
            _ = try await self.exportJSONLBackup()
        }
    }

    /// Tests connectivity and non-interactive authentication to the configured Git remote (`git ls-remote`).
    public func testGitBackupRemote() async throws -> String {
        let service = await gitBackupService()
        return try await service.testRemoteConnection()
    }

    /// Creates a new private GitHub repository using the local `gh` CLI with zero prompts,
    /// wires it as `origin`, persists the updated backup config, and returns `(remoteURL, webURL)`.
    public func createPrivateGitHubBackupRepo(name: String) async throws -> (remoteURL: String, webURL: String) {
        let service = await gitBackupService()
        let created = try await service.createPrivateGitHubRepo(name: name)
        let updatedConfig = await service.loadConfig()
        if updatedConfig.isEnabled && updatedConfig.cadence.intervalSeconds != nil {
            await service.startScheduler(exportBackup: makeScheduledGitBackupExporter())
        }
        return created
    }

    /// Starts the periodic Git auto-backup scheduler if backup is enabled and a non-manual cadence is selected.
    public func startGitBackupSchedulerIfEnabled() async {
        let service = await gitBackupService()
        let config = await service.loadConfig()
        if config.isEnabled && config.cadence.intervalSeconds != nil {
            await service.startScheduler(exportBackup: makeScheduledGitBackupExporter())
        } else {
            await service.stopScheduler()
        }
    }

    /// Stops any active periodic Git auto-backup scheduler for this vault.
    public func stopGitBackupScheduler() async {
        let service = await gitBackupService()
        await service.stopScheduler()
    }

    // MARK: - Private Helpers

    private func gitBackupService() async -> VaultGitBackupService {
        await GitBackupServiceRegistry.shared.service(for: vaultURL)
    }

    private func makeScheduledGitBackupExporter() -> @Sendable () async throws -> Void {
        { [weak self] in
            guard let self else { return }
            _ = try await self.exportJSONLBackup()
        }
    }
}
