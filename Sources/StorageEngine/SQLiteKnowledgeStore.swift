import CoreModels
import Foundation

/// Canonical durable relational store backed by `<vault>/state/knowledge.sqlite` (PRD §§3.4, 6.2).
///
/// Architectural guarantees (Binding Reconciliation #1):
/// - WAL mode, `synchronous = NORMAL`, `foreign_keys = ON`, explicit `PRAGMA user_version` migrations.
/// - NEVER wiped on re-index or embedding model upgrades.
/// - Contains ZERO derived chunks, FTS5 tables, or embedding vectors (all derived vectors live
///   exclusively in disposable `.cache/search-index.sqlite`).
/// - Enforces Snapshot Retention Guard: refuses deleting any `SourceSnapshot` while any referencing
///   `SourceAnchor` has `anchorStatus` in `[.stalePendingReview, .sourceRemoved]`.
/// - Supports idempotent append-only JSONL backups via `VaultBackupExporter`.
public actor SQLiteKnowledgeStore: KnowledgeStoreProtocol {
    public static let currentSchemaVersion: Int = 3

    public let databasePath: String
    private let connection: SQLiteConnection
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let backupExporter: VaultBackupExporter

    /// Opens or creates `<vaultRootURL>/state/knowledge.sqlite`.
    public init(vaultRootURL: URL) throws {
        let dbURL = vaultRootURL
            .appendingPathComponent("state", isDirectory: true)
            .appendingPathComponent("knowledge.sqlite", isDirectory: false)
        try self.init(databaseURL: dbURL)
    }

    /// Opens or creates a canonical knowledge database at `databaseURL`.
    public init(databaseURL: URL) throws {
        let conn = try SQLiteConnection(path: databaseURL.path, configuration: .canonicalDefault)
        try self.init(connection: conn)
    }

    /// Creates an in-memory `SQLiteKnowledgeStore` for isolated unit tests.
    public init(inMemory: Bool = true) throws {
        precondition(inMemory, "Use init(databaseURL:) or init(vaultRootURL:) for on-disk stores")
        let conn = try SQLiteConnection(path: ":memory:", configuration: .canonicalDefault)
        try self.init(connection: conn)
    }

    /// Wraps an existing `SQLiteConnection` and ensures migrations are applied.
    public init(connection: SQLiteConnection) throws {
        self.databasePath = connection.path
        self.connection = connection
        self.backupExporter = VaultBackupExporter()

        let jsonEncoder = JSONEncoder()
        jsonEncoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        jsonEncoder.dateEncodingStrategy = .deferredToDate
        self.encoder = jsonEncoder

        let jsonDecoder = JSONDecoder()
        jsonDecoder.dateDecodingStrategy = .deferredToDate
        self.decoder = jsonDecoder

        try Self.migrateIfNeeded(connection: connection)
    }

    // MARK: - Introspection & Lifecycle

    public func schemaVersion() throws -> Int {
        try connection.userVersion()
    }

    public func tableNames() throws -> Set<String> {
        try connection.tableNames()
    }

    public func journalMode() throws -> String {
        try connection.journalMode()
    }

    public func foreignKeysEnabled() throws -> Bool {
        try connection.foreignKeysEnabled()
    }

    public func close() {
        connection.close()
    }

    // MARK: - Projects

    public func createProject(_ project: Project) async throws {
        let sql = """
        INSERT INTO projects (
            id, slug, name, summary, icon_name, accent_color_hex,
            is_archived, sort_order, created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        try connection.run(sql, bindings: [
            .ulid(project.id),
            .text(project.slug),
            .text(project.name),
            .text(project.summary),
            .text(project.iconName),
            .text(project.accentColorHex),
            .bool(project.isArchived),
            .int(project.sortOrder),
            .date(project.createdAt),
            .date(project.updatedAt)
        ])
    }

    public func fetchProject(id: ULID) async throws -> Project? {
        guard let row = try connection.queryOne(
            "SELECT * FROM projects WHERE id = ?;",
            bindings: [.ulid(id)]
        ) else {
            return nil
        }
        return try decodeProject(row)
    }

    public func fetchProject(slug: String) async throws -> Project? {
        guard let row = try connection.queryOne(
            "SELECT * FROM projects WHERE slug = ?;",
            bindings: [.text(slug)]
        ) else {
            return nil
        }
        return try decodeProject(row)
    }

    public func listProjects(includeArchived: Bool) async throws -> [Project] {
        let rows: [SQLiteRow]
        if includeArchived {
            rows = try connection.query(
                "SELECT * FROM projects ORDER BY sort_order ASC, created_at ASC, id ASC;"
            )
        } else {
            rows = try connection.query(
                "SELECT * FROM projects WHERE is_archived = 0 ORDER BY sort_order ASC, created_at ASC, id ASC;"
            )
        }
        return try rows.map(decodeProject)
    }

    public func updateProject(_ project: Project) async throws {
        let sql = """
        UPDATE projects SET
            slug = ?,
            name = ?,
            summary = ?,
            icon_name = ?,
            accent_color_hex = ?,
            is_archived = ?,
            sort_order = ?,
            updated_at = ?
        WHERE id = ?;
        """
        let changes = try connection.run(sql, bindings: [
            .text(project.slug),
            .text(project.name),
            .text(project.summary),
            .text(project.iconName),
            .text(project.accentColorHex),
            .bool(project.isArchived),
            .int(project.sortOrder),
            .date(project.updatedAt),
            .ulid(project.id)
        ])
        if changes == 0 {
            throw StorageError.notFound(entity: "Project", id: project.id.canonicalString)
        }
    }

    /// Deletes a project and detaches any referencing notebooks/conversations (`project_id = NULL`)
    /// so deleting a project never destroys durable notebooks, notes, flashcards, or review history.
    public func deleteProject(id: ULID) async throws {
        try connection.inTransaction { conn in
            let now = Date()
            try conn.run(
                "UPDATE notebooks SET project_id = NULL, updated_at = ? WHERE project_id = ?;",
                bindings: [.date(now), .ulid(id)]
            )
            try conn.run(
                "UPDATE conversations SET project_id = NULL, updated_at = ? WHERE project_id = ?;",
                bindings: [.date(now), .ulid(id)]
            )
            try conn.run("DELETE FROM projects WHERE id = ?;", bindings: [.ulid(id)])
        }
    }

    // MARK: - Notebooks

    public func createNotebook(_ notebook: Notebook) async throws {
        let sql = """
        INSERT INTO notebooks (
            id, project_id, slug, title, summary, icon_name, accent_color_hex,
            vault_rel_path, default_target_retention, daily_new_card_limit,
            strict_grounding_mode, include_user_notes_in_rag,
            created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        try connection.run(sql, bindings: [
            .ulid(notebook.id),
            .ulid(notebook.projectID),
            .text(notebook.slug),
            .text(notebook.title),
            .text(notebook.summary),
            .text(notebook.iconName),
            .text(notebook.accentColorHex),
            .text(notebook.vaultRelPath),
            .real(notebook.defaultTargetRetention),
            .int(notebook.dailyNewCardLimit),
            .text(notebook.strictGroundingMode.rawValue),
            .bool(notebook.includeUserNotesInRAG),
            .date(notebook.createdAt),
            .date(notebook.updatedAt)
        ])
    }

    public func fetchNotebook(id: ULID) async throws -> Notebook? {
        guard let row = try connection.queryOne(
            "SELECT * FROM notebooks WHERE id = ?;",
            bindings: [.ulid(id)]
        ) else {
            return nil
        }
        return try decodeNotebook(row)
    }

    public func fetchNotebook(slug: String) async throws -> Notebook? {
        guard let row = try connection.queryOne(
            "SELECT * FROM notebooks WHERE slug = ?;",
            bindings: [.text(slug)]
        ) else {
            return nil
        }
        return try decodeNotebook(row)
    }

    public func listNotebooks() async throws -> [Notebook] {
        let rows = try connection.query("SELECT * FROM notebooks ORDER BY created_at ASC, id ASC;")
        return try rows.map(decodeNotebook)
    }

    public func listNotebooks(projectID: ULID?) async throws -> [Notebook] {
        guard let projectID else {
            return try await listNotebooks()
        }
        let rows = try connection.query(
            "SELECT * FROM notebooks WHERE project_id = ? ORDER BY created_at ASC, id ASC;",
            bindings: [.ulid(projectID)]
        )
        return try rows.map(decodeNotebook)
    }

    public func updateNotebook(_ notebook: Notebook) async throws {
        let sql = """
        UPDATE notebooks SET
            project_id = ?,
            slug = ?,
            title = ?,
            summary = ?,
            icon_name = ?,
            accent_color_hex = ?,
            vault_rel_path = ?,
            default_target_retention = ?,
            daily_new_card_limit = ?,
            strict_grounding_mode = ?,
            include_user_notes_in_rag = ?,
            updated_at = ?
        WHERE id = ?;
        """
        let changes = try connection.run(sql, bindings: [
            .ulid(notebook.projectID),
            .text(notebook.slug),
            .text(notebook.title),
            .text(notebook.summary),
            .text(notebook.iconName),
            .text(notebook.accentColorHex),
            .text(notebook.vaultRelPath),
            .real(notebook.defaultTargetRetention),
            .int(notebook.dailyNewCardLimit),
            .text(notebook.strictGroundingMode.rawValue),
            .bool(notebook.includeUserNotesInRAG),
            .date(notebook.updatedAt),
            .ulid(notebook.id)
        ])
        if changes == 0 {
            throw StorageError.notFound(entity: "Notebook", id: notebook.id.canonicalString)
        }
    }

    public func deleteNotebook(id: ULID) async throws {
        try connection.inTransaction { conn in
            // Explicitly clear anchors scoped to this notebook's sources first so
            // the Snapshot Retention Guard does not block intentional whole-notebook deletion.
            try conn.run(
                """
                DELETE FROM source_anchors
                WHERE source_id IN (SELECT id FROM sources WHERE notebook_id = ?);
                """,
                bindings: [.ulid(id)]
            )
            try conn.run("DELETE FROM notebooks WHERE id = ?;", bindings: [.ulid(id)])
        }
    }

    // MARK: - Persistent Conversations & Messages

    public func createConversation(_ conversation: Conversation) async throws {
        let selectedSourcesJSON = try encodeJSONString(conversation.selectedSourceIDs)
        let sql = """
        INSERT INTO conversations (
            id, notebook_id, project_id, title, provider_kind, model_id,
            grounding_mode, selected_source_ids_json, provider_session_id,
            is_pinned, message_count, last_message_preview,
            created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        try connection.run(sql, bindings: [
            .ulid(conversation.id),
            .ulid(conversation.notebookID),
            .ulid(conversation.projectID),
            .text(conversation.title),
            .text(conversation.providerKind.rawValue),
            .text(conversation.modelID),
            .text(conversation.groundingMode.rawValue),
            .text(selectedSourcesJSON),
            .text(conversation.providerSessionID),
            .bool(conversation.isPinned),
            .int(conversation.messageCount),
            .text(conversation.lastMessagePreview),
            .date(conversation.createdAt),
            .date(conversation.updatedAt)
        ])
    }

    public func fetchConversation(id: ULID) async throws -> Conversation? {
        guard let row = try connection.queryOne(
            "SELECT * FROM conversations WHERE id = ?;",
            bindings: [.ulid(id)]
        ) else {
            return nil
        }
        return try decodeConversation(row)
    }

    public func listConversations(notebookID: ULID) async throws -> [Conversation] {
        let rows = try connection.query(
            """
            SELECT * FROM conversations
            WHERE notebook_id = ?
            ORDER BY is_pinned DESC, updated_at DESC, id DESC;
            """,
            bindings: [.ulid(notebookID)]
        )
        return try rows.map(decodeConversation)
    }

    public func listConversations(projectID: ULID) async throws -> [Conversation] {
        let rows = try connection.query(
            """
            SELECT * FROM conversations
            WHERE project_id = ?
               OR notebook_id IN (SELECT id FROM notebooks WHERE project_id = ?)
            ORDER BY is_pinned DESC, updated_at DESC, id DESC;
            """,
            bindings: [.ulid(projectID), .ulid(projectID)]
        )
        return try rows.map(decodeConversation)
    }

    public func updateConversation(_ conversation: Conversation) async throws {
        let selectedSourcesJSON = try encodeJSONString(conversation.selectedSourceIDs)
        let sql = """
        UPDATE conversations SET
            project_id = ?,
            title = ?,
            provider_kind = ?,
            model_id = ?,
            grounding_mode = ?,
            selected_source_ids_json = ?,
            provider_session_id = ?,
            is_pinned = ?,
            message_count = ?,
            last_message_preview = ?,
            updated_at = ?
        WHERE id = ?;
        """
        let changes = try connection.run(sql, bindings: [
            .ulid(conversation.projectID),
            .text(conversation.title),
            .text(conversation.providerKind.rawValue),
            .text(conversation.modelID),
            .text(conversation.groundingMode.rawValue),
            .text(selectedSourcesJSON),
            .text(conversation.providerSessionID),
            .bool(conversation.isPinned),
            .int(conversation.messageCount),
            .text(conversation.lastMessagePreview),
            .date(conversation.updatedAt),
            .ulid(conversation.id)
        ])
        if changes == 0 {
            throw StorageError.notFound(entity: "Conversation", id: conversation.id.canonicalString)
        }
    }

    public func deleteConversation(id: ULID) async throws {
        try connection.run("DELETE FROM conversations WHERE id = ?;", bindings: [.ulid(id)])
    }

    public func appendConversationMessage(_ message: ConversationMessage) async throws {
        let retrievedJSON = try encodeJSONString(message.retrievedChips)
        let verifiedJSON = try encodeJSONString(message.verifiedCitations)
        let preview = Self.makeMessagePreview(from: message.contentMarkdown)

        try connection.inTransaction { conn in
            let insertSQL = """
            INSERT INTO conversation_messages (
                id, conversation_id, role, content_md, grounding_mode,
                provider_label, rail_latency_ms, total_latency_ms,
                retrieved_chips_json, verified_citations_json,
                warning_message, created_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            try conn.run(insertSQL, bindings: [
                .ulid(message.id),
                .ulid(message.conversationID),
                .text(message.role.rawValue),
                .text(message.contentMarkdown),
                .text(message.groundingMode.rawValue),
                .text(message.providerLabel),
                .int(message.railLatencyMs),
                .int(message.totalLatencyMs),
                .text(retrievedJSON),
                .text(verifiedJSON),
                .text(message.warningMessage),
                .date(message.createdAt)
            ])

            try conn.run(
                """
                UPDATE conversations
                SET message_count = (
                        SELECT COUNT(*) FROM conversation_messages WHERE conversation_id = ?
                    ),
                    last_message_preview = ?,
                    updated_at = CASE WHEN updated_at >= ? THEN updated_at ELSE ? END
                WHERE id = ?;
                """,
                bindings: [
                    .ulid(message.conversationID),
                    .text(preview),
                    .date(message.createdAt),
                    .date(message.createdAt),
                    .ulid(message.conversationID)
                ]
            )
        }
    }

    public func listConversationMessages(conversationID: ULID) async throws -> [ConversationMessage] {
        let rows = try connection.query(
            """
            SELECT * FROM conversation_messages
            WHERE conversation_id = ?
            ORDER BY created_at ASC, id ASC;
            """,
            bindings: [.ulid(conversationID)]
        )
        return try rows.map(decodeConversationMessage)
    }

    // MARK: - Sources & WatchPolicy

    public func upsertSource(_ source: Source) async throws {
        let sql = """
        INSERT INTO sources (
            id, notebook_id, canonical_url, title, source_type, trust_tier,
            version_mode, pinned_ref, current_snapshot_id, etag, last_modified,
            status, is_selected_for_qa, extraction_tier, created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            canonical_url = excluded.canonical_url,
            title = excluded.title,
            source_type = excluded.source_type,
            trust_tier = excluded.trust_tier,
            version_mode = excluded.version_mode,
            pinned_ref = excluded.pinned_ref,
            current_snapshot_id = excluded.current_snapshot_id,
            etag = excluded.etag,
            last_modified = excluded.last_modified,
            status = excluded.status,
            is_selected_for_qa = excluded.is_selected_for_qa,
            extraction_tier = excluded.extraction_tier,
            updated_at = excluded.updated_at;
        """
        try connection.run(sql, bindings: [
            .ulid(source.id),
            .ulid(source.notebookID),
            .text(source.canonicalURL),
            .text(source.title),
            .text(source.sourceType.rawValue),
            .text(source.trustTier.rawValue),
            .text(source.versionMode.rawValue),
            .text(source.pinnedRef),
            .ulid(source.currentSnapshotID),
            .text(source.etag),
            .text(source.lastModified),
            .text(source.status.rawValue),
            .bool(source.isSelectedForQA),
            .int(source.extractionTier?.rawValue),
            .date(source.createdAt),
            .date(source.updatedAt)
        ])
    }

    public func fetchSource(id: ULID) async throws -> Source? {
        guard let row = try connection.queryOne(
            "SELECT * FROM sources WHERE id = ?;",
            bindings: [.ulid(id)]
        ) else {
            return nil
        }
        return try decodeSource(row)
    }

    public func listSources(notebookID: ULID) async throws -> [Source] {
        let rows = try connection.query(
            "SELECT * FROM sources WHERE notebook_id = ? ORDER BY created_at ASC, id ASC;",
            bindings: [.ulid(notebookID)]
        )
        return try rows.map(decodeSource)
    }

    public func setSourceSelected(sourceID: ULID, isSelected: Bool) async throws {
        let changes = try connection.run(
            "UPDATE sources SET is_selected_for_qa = ?, updated_at = ? WHERE id = ?;",
            bindings: [.bool(isSelected), .date(Date()), .ulid(sourceID)]
        )
        if changes == 0 {
            throw StorageError.notFound(entity: "Source", id: sourceID.canonicalString)
        }
    }

    public func upsertWatchPolicy(_ policy: WatchPolicy) async throws {
        let sql = """
        INSERT INTO watch_policies (
            id, source_id, enabled, cadence, last_pinged_at, last_changed_at,
            auto_promote_child_pages, consecutive_errors, notify_immediately
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(source_id) DO UPDATE SET
            enabled = excluded.enabled,
            cadence = excluded.cadence,
            last_pinged_at = excluded.last_pinged_at,
            last_changed_at = excluded.last_changed_at,
            auto_promote_child_pages = excluded.auto_promote_child_pages,
            consecutive_errors = excluded.consecutive_errors,
            notify_immediately = excluded.notify_immediately;
        """
        try connection.run(sql, bindings: [
            .ulid(policy.id),
            .ulid(policy.sourceID),
            .bool(policy.enabled),
            .text(policy.cadence.rawValue),
            .date(policy.lastPingedAt),
            .date(policy.lastChangedAt),
            .bool(policy.autoPromoteChildPages),
            .int(policy.consecutiveErrors),
            .bool(policy.notifyImmediately)
        ])
    }

    public func fetchWatchPolicy(sourceID: ULID) async throws -> WatchPolicy? {
        guard let row = try connection.queryOne(
            "SELECT * FROM watch_policies WHERE source_id = ?;",
            bindings: [.ulid(sourceID)]
        ) else {
            return nil
        }
        return try decodeWatchPolicy(row)
    }

    // MARK: - Snapshots & SourceAnchors (+ Snapshot Retention Guard)

    public func saveSnapshot(_ snapshot: SourceSnapshot) async throws {
        let sectionHashesJSON = try encodeJSONString(snapshot.sectionHashes)
        let diffSummaryJSON = try snapshot.diffSummary.map { try encodeJSONString($0) }

        let sql = """
        INSERT INTO source_snapshots (
            id, source_id, version_seq, content_sha256, section_hashes_json,
            markdown_rel_path, raw_artifact_rel_path, diff_summary_json, fetched_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            version_seq = excluded.version_seq,
            content_sha256 = excluded.content_sha256,
            section_hashes_json = excluded.section_hashes_json,
            markdown_rel_path = excluded.markdown_rel_path,
            raw_artifact_rel_path = excluded.raw_artifact_rel_path,
            diff_summary_json = excluded.diff_summary_json,
            fetched_at = excluded.fetched_at;
        """
        try connection.run(sql, bindings: [
            .ulid(snapshot.id),
            .ulid(snapshot.sourceID),
            .int(snapshot.versionSeq),
            .text(snapshot.contentSHA256),
            .text(sectionHashesJSON),
            .text(snapshot.markdownRelPath),
            .text(snapshot.rawArtifactRelPath),
            .text(diffSummaryJSON),
            .date(snapshot.fetchedAt)
        ])
    }

    public func fetchSnapshot(id: ULID) async throws -> SourceSnapshot? {
        guard let row = try connection.queryOne(
            "SELECT * FROM source_snapshots WHERE id = ?;",
            bindings: [.ulid(id)]
        ) else {
            return nil
        }
        return try decodeSnapshot(row)
    }

    public func listSnapshots(sourceID: ULID) async throws -> [SourceSnapshot] {
        let rows = try connection.query(
            "SELECT * FROM source_snapshots WHERE source_id = ? ORDER BY version_seq ASC, fetched_at ASC, id ASC;",
            bindings: [.ulid(sourceID)]
        )
        return try rows.map(decodeSnapshot)
    }

    /// Returns `true` only when no referencing `SourceAnchor` is in `.stalePendingReview` or `.sourceRemoved`.
    public func canDeleteSnapshot(id: ULID) async throws -> Bool {
        let blockingCount = try connection.scalarInt64(
            """
            SELECT COUNT(*) FROM source_anchors
            WHERE snapshot_id = ?
              AND anchor_status IN ('stale_pending_review', 'source_removed');
            """,
            bindings: [.ulid(id)]
        ) ?? 0
        return blockingCount == 0
    }

    /// Deletes a `SourceSnapshot` ONLY if no referencing `SourceAnchor` has `anchorStatus`
    /// in `[.stalePendingReview, .sourceRemoved]` (Snapshot Retention Guard, PRD FR-2.3 & §6.2).
    public func deleteSnapshot(id: ULID) async throws {
        try connection.inTransaction { conn in
            let blockingCount = try conn.scalarInt64(
                """
                SELECT COUNT(*) FROM source_anchors
                WHERE snapshot_id = ?
                  AND anchor_status IN ('stale_pending_review', 'source_removed');
                """,
                bindings: [.ulid(id)]
            ) ?? 0

            if blockingCount > 0 {
                throw StorageError.constraintViolation(
                    message: "Snapshot Retention Guard refused deleting SourceSnapshot \(id.canonicalString): \(blockingCount) referencing SourceAnchor(s) still require review (stale_pending_review or source_removed)."
                )
            }

            // Clear dangling current_snapshot_id pointer on parent Source if set to this snapshot.
            try conn.run(
                "UPDATE sources SET current_snapshot_id = NULL WHERE current_snapshot_id = ?;",
                bindings: [.ulid(id)]
            )

            let deleted = try conn.run(
                "DELETE FROM source_snapshots WHERE id = ?;",
                bindings: [.ulid(id)]
            )
            if deleted == 0 {
                throw StorageError.notFound(entity: "SourceSnapshot", id: id.canonicalString)
            }
        }
    }

    public func upsertAnchor(_ anchor: SourceAnchor) async throws {
        let sql = """
        INSERT INTO source_anchors (
            id, source_id, snapshot_id, heading_path, quote_exact,
            quote_prefix, quote_suffix, char_start, char_end, page_number,
            anchor_status, last_similarity, previous_quote_exact, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            snapshot_id = excluded.snapshot_id,
            heading_path = excluded.heading_path,
            quote_exact = excluded.quote_exact,
            quote_prefix = excluded.quote_prefix,
            quote_suffix = excluded.quote_suffix,
            char_start = excluded.char_start,
            char_end = excluded.char_end,
            page_number = excluded.page_number,
            anchor_status = excluded.anchor_status,
            last_similarity = excluded.last_similarity,
            previous_quote_exact = excluded.previous_quote_exact,
            updated_at = excluded.updated_at;
        """
        try connection.run(sql, bindings: [
            .ulid(anchor.id),
            .ulid(anchor.sourceID),
            .ulid(anchor.snapshotID),
            .text(anchor.headingPath),
            .text(anchor.quoteExact),
            .text(anchor.quotePrefix),
            .text(anchor.quoteSuffix),
            .int(anchor.charStart),
            .int(anchor.charEnd),
            .int(anchor.pageNumber),
            .text(anchor.anchorStatus.rawValue),
            .real(anchor.lastSimilarity),
            .text(anchor.previousQuoteExact),
            .date(anchor.updatedAt)
        ])
    }

    public func fetchAnchor(id: ULID) async throws -> SourceAnchor? {
        guard let row = try connection.queryOne(
            "SELECT * FROM source_anchors WHERE id = ?;",
            bindings: [.ulid(id)]
        ) else {
            return nil
        }
        return try decodeAnchor(row)
    }

    public func listAnchors(sourceID: ULID) async throws -> [SourceAnchor] {
        let rows = try connection.query(
            "SELECT * FROM source_anchors WHERE source_id = ? ORDER BY updated_at ASC, id ASC;",
            bindings: [.ulid(sourceID)]
        )
        return try rows.map(decodeAnchor)
    }

    public func listAnchors(snapshotID: ULID) async throws -> [SourceAnchor] {
        let rows = try connection.query(
            "SELECT * FROM source_anchors WHERE snapshot_id = ? ORDER BY char_start ASC, id ASC;",
            bindings: [.ulid(snapshotID)]
        )
        return try rows.map(decodeAnchor)
    }

    public func listStaleAnchors(notebookID: ULID) async throws -> [SourceAnchor] {
        let rows = try connection.query(
            """
            SELECT a.* FROM source_anchors a
            INNER JOIN sources s ON s.id = a.source_id
            WHERE s.notebook_id = ?
              AND a.anchor_status IN ('stale_pending_review', 'source_removed')
            ORDER BY a.updated_at DESC, a.id ASC;
            """,
            bindings: [.ulid(notebookID)]
        )
        return try rows.map(decodeAnchor)
    }

    // MARK: - CrawlJobs & Quarantined CrawlCandidates

    public func upsertCrawlJob(_ job: CrawlJob) async throws {
        let seedURLsJSON = try encodeJSONString(job.seedURLs)
        let domainRulesJSON = try encodeJSONString(job.domainRules)
        let sql = """
        INSERT INTO crawl_jobs (
            id, notebook_id, seed_urls_json, mode, max_depth, max_pages,
            max_response_bytes, max_total_bytes, domain_rules_json,
            relevance_threshold, status, pages_fetched, pages_staged,
            pages_filtered, error_summary, created_at, completed_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            seed_urls_json = excluded.seed_urls_json,
            mode = excluded.mode,
            max_depth = excluded.max_depth,
            max_pages = excluded.max_pages,
            max_response_bytes = excluded.max_response_bytes,
            max_total_bytes = excluded.max_total_bytes,
            domain_rules_json = excluded.domain_rules_json,
            relevance_threshold = excluded.relevance_threshold,
            status = excluded.status,
            pages_fetched = excluded.pages_fetched,
            pages_staged = excluded.pages_staged,
            pages_filtered = excluded.pages_filtered,
            error_summary = excluded.error_summary,
            completed_at = excluded.completed_at;
        """
        try connection.run(sql, bindings: [
            .ulid(job.id),
            .ulid(job.notebookID),
            .text(seedURLsJSON),
            .text(job.mode.rawValue),
            .int(job.maxDepth),
            .int(job.maxPages),
            .int(job.maxResponseBytes),
            .int(job.maxTotalBytes),
            .text(domainRulesJSON),
            .real(job.relevanceThreshold),
            .text(job.status.rawValue),
            .int(job.pagesFetched),
            .int(job.pagesStaged),
            .int(job.pagesFiltered),
            .text(job.errorSummary),
            .date(job.createdAt),
            .date(job.completedAt)
        ])
    }

    public func fetchCrawlJob(id: ULID) async throws -> CrawlJob? {
        guard let row = try connection.queryOne(
            "SELECT * FROM crawl_jobs WHERE id = ?;",
            bindings: [.ulid(id)]
        ) else {
            return nil
        }
        return try decodeCrawlJob(row)
    }

    public func listCrawlJobs(notebookID: ULID) async throws -> [CrawlJob] {
        let rows = try connection.query(
            "SELECT * FROM crawl_jobs WHERE notebook_id = ? ORDER BY created_at DESC, id ASC;",
            bindings: [.ulid(notebookID)]
        )
        return try rows.map(decodeCrawlJob)
    }

    public func upsertCrawlCandidate(_ candidate: CrawlCandidate) async throws {
        let matchedConceptsJSON = try encodeJSONString(candidate.matchedConceptIDs)
        let host = Self.normalizedHost(fromURLString: candidate.canonicalURL)

        try connection.inTransaction { conn in
            let sql = """
            INSERT INTO crawl_candidates (
                id, crawl_job_id, notebook_id, canonical_url, host, title, snippet,
                preview_markdown_rel_path, word_count, simhash_64, content_sha256,
                relevance_score, matched_concept_ids_json, triage_status,
                extraction_tier, needs_manual_capture_reason, discovered_at, triaged_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                crawl_job_id = excluded.crawl_job_id,
                canonical_url = excluded.canonical_url,
                host = excluded.host,
                title = excluded.title,
                snippet = excluded.snippet,
                preview_markdown_rel_path = excluded.preview_markdown_rel_path,
                word_count = excluded.word_count,
                simhash_64 = excluded.simhash_64,
                content_sha256 = excluded.content_sha256,
                relevance_score = excluded.relevance_score,
                matched_concept_ids_json = excluded.matched_concept_ids_json,
                triage_status = excluded.triage_status,
                extraction_tier = excluded.extraction_tier,
                needs_manual_capture_reason = excluded.needs_manual_capture_reason,
                triaged_at = excluded.triaged_at;
            """
            try conn.run(sql, bindings: [
                .ulid(candidate.id),
                .ulid(candidate.crawlJobID),
                .ulid(candidate.notebookID),
                .text(candidate.canonicalURL),
                .text(host),
                .text(candidate.title),
                .text(candidate.snippet),
                .text(candidate.previewMarkdownRelPath),
                .int(candidate.wordCount),
                .uint64(candidate.simhash64),
                .text(candidate.contentSHA256),
                .real(candidate.relevanceScore),
                .text(matchedConceptsJSON),
                .text(candidate.triageStatus.rawValue),
                .int(candidate.extractionTier.rawValue),
                .text(candidate.needsManualCaptureReason),
                .date(candidate.discoveredAt),
                .date(candidate.triagedAt)
            ])

            if candidate.triageStatus == .domainMuted, let host {
                try conn.run(
                    """
                    INSERT OR IGNORE INTO muted_domains (notebook_id, host, muted_at)
                    VALUES (?, ?, ?);
                    """,
                    bindings: [.ulid(candidate.notebookID), .text(host), .date(candidate.triagedAt ?? Date())]
                )
            }
        }
    }

    public func fetchCrawlCandidate(id: ULID) async throws -> CrawlCandidate? {
        guard let row = try connection.queryOne(
            "SELECT * FROM crawl_candidates WHERE id = ?;",
            bindings: [.ulid(id)]
        ) else {
            return nil
        }
        return try decodeCrawlCandidate(row)
    }

    public func listCrawlCandidates(
        notebookID: ULID,
        status: TriageStatus?
    ) async throws -> [CrawlCandidate] {
        let rows: [SQLiteRow]
        if let status {
            rows = try connection.query(
                """
                SELECT * FROM crawl_candidates
                WHERE notebook_id = ? AND triage_status = ?
                ORDER BY relevance_score DESC, discovered_at DESC, id ASC;
                """,
                bindings: [.ulid(notebookID), .text(status.rawValue)]
            )
        } else {
            rows = try connection.query(
                """
                SELECT * FROM crawl_candidates
                WHERE notebook_id = ?
                ORDER BY relevance_score DESC, discovered_at DESC, id ASC;
                """,
                bindings: [.ulid(notebookID)]
            )
        }
        return try rows.map(decodeCrawlCandidate)
    }

    public func updateCandidateTriage(
        candidateID: ULID,
        status: TriageStatus,
        triagedAt: Date
    ) async throws {
        try connection.inTransaction { conn in
            guard let row = try conn.queryOne(
                "SELECT notebook_id, canonical_url, host FROM crawl_candidates WHERE id = ?;",
                bindings: [.ulid(candidateID)]
            ) else {
                throw StorageError.notFound(entity: "CrawlCandidate", id: candidateID.canonicalString)
            }

            try conn.run(
                """
                UPDATE crawl_candidates
                SET triage_status = ?, triaged_at = ?
                WHERE id = ?;
                """,
                bindings: [.text(status.rawValue), .date(triagedAt), .ulid(candidateID)]
            )

            if status == .domainMuted {
                let notebookID = try row.ulid("notebook_id")
                let host = try row.optionalString("host")
                    ?? Self.normalizedHost(fromURLString: try row.string("canonical_url"))
                if let host {
                    try conn.run(
                        """
                        INSERT OR IGNORE INTO muted_domains (notebook_id, host, muted_at)
                        VALUES (?, ?, ?);
                        """,
                        bindings: [.ulid(notebookID), .text(host), .date(triagedAt)]
                    )
                }
            }
        }
    }

    public func isDomainMuted(notebookID: ULID, host: String) async throws -> Bool {
        let normalized = Self.normalizeHostToken(host)
        guard !normalized.isEmpty else { return false }

        let mutedRowCount = try connection.scalarInt64(
            "SELECT COUNT(*) FROM muted_domains WHERE notebook_id = ? AND host = ?;",
            bindings: [.ulid(notebookID), .text(normalized)]
        ) ?? 0
        if mutedRowCount > 0 {
            return true
        }

        let candidateCount = try connection.scalarInt64(
            """
            SELECT COUNT(*) FROM crawl_candidates
            WHERE notebook_id = ? AND host = ? AND triage_status = 'domain_muted';
            """,
            bindings: [.ulid(notebookID), .text(normalized)]
        ) ?? 0
        return candidateCount > 0
    }

    // MARK: - Notes & NoteAnchors

    public func upsertNote(_ note: Note) async throws {
        let conceptIDsJSON = try encodeJSONString(note.conceptIDs)
        let sql = """
        INSERT INTO notes (
            id, notebook_id, file_rel_path, title, note_type,
            concept_ids_json, body_sha256, staleness_status,
            is_starred, created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            file_rel_path = excluded.file_rel_path,
            title = excluded.title,
            note_type = excluded.note_type,
            concept_ids_json = excluded.concept_ids_json,
            body_sha256 = excluded.body_sha256,
            staleness_status = excluded.staleness_status,
            is_starred = excluded.is_starred,
            updated_at = excluded.updated_at;
        """
        try connection.run(sql, bindings: [
            .ulid(note.id),
            .ulid(note.notebookID),
            .text(note.fileRelPath),
            .text(note.title),
            .text(note.noteType.rawValue),
            .text(conceptIDsJSON),
            .text(note.bodySHA256),
            .text(note.stalenessStatus.rawValue),
            .bool(note.isStarred),
            .date(note.createdAt),
            .date(note.updatedAt)
        ])
    }

    public func fetchNote(id: ULID) async throws -> Note? {
        guard let row = try connection.queryOne(
            "SELECT * FROM notes WHERE id = ?;",
            bindings: [.ulid(id)]
        ) else {
            return nil
        }
        return try decodeNote(row)
    }

    public func fetchNote(notebookID: ULID, fileRelPath: String) async throws -> Note? {
        guard let row = try connection.queryOne(
            "SELECT * FROM notes WHERE notebook_id = ? AND file_rel_path = ?;",
            bindings: [.ulid(notebookID), .text(fileRelPath)]
        ) else {
            return nil
        }
        return try decodeNote(row)
    }

    public func listNotes(notebookID: ULID) async throws -> [Note] {
        let rows = try connection.query(
            "SELECT * FROM notes WHERE notebook_id = ? ORDER BY updated_at DESC, id ASC;",
            bindings: [.ulid(notebookID)]
        )
        return try rows.map(decodeNote)
    }

    public func deleteNote(id: ULID) async throws {
        try connection.run("DELETE FROM notes WHERE id = ?;", bindings: [.ulid(id)])
    }

    public func replaceNoteAnchors(noteID: ULID, anchors: [NoteAnchor]) async throws {
        try connection.inTransaction { conn in
            try conn.run("DELETE FROM note_anchors WHERE note_id = ?;", bindings: [.ulid(noteID)])
            for anchor in anchors {
                try conn.run(
                    """
                    INSERT OR REPLACE INTO note_anchors (note_id, anchor_id, citation_key)
                    VALUES (?, ?, ?);
                    """,
                    bindings: [
                        .ulid(noteID),
                        .ulid(anchor.anchorID),
                        .text(anchor.citationKey)
                    ]
                )
            }
        }
    }

    public func listNoteAnchors(noteID: ULID) async throws -> [NoteAnchor] {
        let rows = try connection.query(
            "SELECT note_id, anchor_id, citation_key FROM note_anchors WHERE note_id = ? ORDER BY citation_key ASC, anchor_id ASC;",
            bindings: [.ulid(noteID)]
        )
        return try rows.map { row in
            NoteAnchor(
                noteID: try row.ulid("note_id"),
                anchorID: try row.ulid("anchor_id"),
                citationKey: try row.string("citation_key")
            )
        }
    }

    // MARK: - Concepts & GraphEdges

    public func upsertConcept(_ concept: Concept) async throws {
        let aliasesJSON = try encodeJSONString(concept.aliases)
        let sql = """
        INSERT INTO concepts (
            id, notebook_id, slug, canonical_name, aliases_json, summary,
            primary_note_id, status, cached_retrievability, cached_median_stability,
            cached_transfer_score, cached_mastery_state, active_item_count,
            due_item_count, leech_item_count, has_stale_anchors,
            has_calibration_warning, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            slug = excluded.slug,
            canonical_name = excluded.canonical_name,
            aliases_json = excluded.aliases_json,
            summary = excluded.summary,
            primary_note_id = excluded.primary_note_id,
            status = excluded.status,
            cached_retrievability = excluded.cached_retrievability,
            cached_median_stability = excluded.cached_median_stability,
            cached_transfer_score = excluded.cached_transfer_score,
            cached_mastery_state = excluded.cached_mastery_state,
            active_item_count = excluded.active_item_count,
            due_item_count = excluded.due_item_count,
            leech_item_count = excluded.leech_item_count,
            has_stale_anchors = excluded.has_stale_anchors,
            has_calibration_warning = excluded.has_calibration_warning,
            updated_at = excluded.updated_at;
        """
        try connection.run(sql, bindings: [
            .ulid(concept.id),
            .ulid(concept.notebookID),
            .text(concept.slug),
            .text(concept.canonicalName),
            .text(aliasesJSON),
            .text(concept.summary),
            .ulid(concept.primaryNoteID),
            .text(concept.status.rawValue),
            .real(concept.cachedRetrievability),
            .real(concept.cachedMedianStability),
            .double(concept.cachedTransferScore),
            .text(concept.cachedMasteryState.rawValue),
            .int(concept.activeItemCount),
            .int(concept.dueItemCount),
            .int(concept.leechItemCount),
            .bool(concept.hasStaleAnchors),
            .bool(concept.hasCalibrationWarning),
            .date(concept.updatedAt)
        ])
    }

    public func fetchConcept(id: ULID) async throws -> Concept? {
        guard let row = try connection.queryOne(
            "SELECT * FROM concepts WHERE id = ?;",
            bindings: [.ulid(id)]
        ) else {
            return nil
        }
        return try decodeConcept(row)
    }

    public func listConcepts(notebookID: ULID) async throws -> [Concept] {
        let rows = try connection.query(
            "SELECT * FROM concepts WHERE notebook_id = ? ORDER BY canonical_name ASC, id ASC;",
            bindings: [.ulid(notebookID)]
        )
        return try rows.map(decodeConcept)
    }

    public func upsertGraphEdge(_ edge: GraphEdge) async throws {
        try insertOrUpdateGraphEdge(edge, on: connection)
    }

    public func listGraphEdges(
        notebookID: ULID,
        includeSuggested: Bool,
        includeRejected: Bool
    ) async throws -> [GraphEdge] {
        var allowedStatuses = ["'verified'"]
        if includeSuggested {
            allowedStatuses.append("'suggested'")
        }
        if includeRejected {
            allowedStatuses.append("'rejected'")
        }
        let statusClause = allowedStatuses.joined(separator: ", ")
        let rows = try connection.query(
            """
            SELECT * FROM graph_edges
            WHERE notebook_id = ? AND status IN (\(statusClause))
            ORDER BY created_at ASC, id ASC;
            """,
            bindings: [.ulid(notebookID)]
        )
        return try rows.map(decodeGraphEdge)
    }

    public func replaceWikilinkEdges(
        notebookID: ULID,
        fromNoteID: ULID,
        edges: [GraphEdge]
    ) async throws {
        try connection.inTransaction { conn in
            try conn.run(
                """
                DELETE FROM graph_edges
                WHERE notebook_id = ?
                  AND from_node_type = 'note'
                  AND from_node_id = ?
                  AND provenance = 'markdown_wikilink';
                """,
                bindings: [.ulid(notebookID), .ulid(fromNoteID)]
            )
            for edge in edges {
                try insertOrUpdateGraphEdge(edge, on: conn)
            }
        }
    }

    // MARK: - StudyItems & Append-Only ReviewEvents

    public func upsertStudyItem(_ item: StudyItem) async throws {
        let choicesJSON = try item.choices.map { try encodeJSONString($0) }
        let rubricJSON = try item.rubric.map { try encodeJSONString($0) }
        let lintIssuesJSON = try encodeJSONString(item.qualityLintIssues)

        try connection.inTransaction { conn in
            let sql = """
            INSERT INTO study_items (
                id, notebook_id, item_type, bloom_level, enrollment_status,
                staleness_status, prompt_md, answer_md, choices_json,
                correct_choice_index, rubric_json, quality_lint_score,
                quality_lint_issues_json, sibling_group_id,
                fsrs_state, fsrs_difficulty, fsrs_stability, fsrs_due_at,
                fsrs_last_review_at, fsrs_reps, fsrs_lapses,
                fsrs_elapsed_days, fsrs_scheduled_days,
                created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                item_type = excluded.item_type,
                bloom_level = excluded.bloom_level,
                enrollment_status = excluded.enrollment_status,
                staleness_status = excluded.staleness_status,
                prompt_md = excluded.prompt_md,
                answer_md = excluded.answer_md,
                choices_json = excluded.choices_json,
                correct_choice_index = excluded.correct_choice_index,
                rubric_json = excluded.rubric_json,
                quality_lint_score = excluded.quality_lint_score,
                quality_lint_issues_json = excluded.quality_lint_issues_json,
                sibling_group_id = excluded.sibling_group_id,
                fsrs_state = excluded.fsrs_state,
                fsrs_difficulty = excluded.fsrs_difficulty,
                fsrs_stability = excluded.fsrs_stability,
                fsrs_due_at = excluded.fsrs_due_at,
                fsrs_last_review_at = excluded.fsrs_last_review_at,
                fsrs_reps = excluded.fsrs_reps,
                fsrs_lapses = excluded.fsrs_lapses,
                fsrs_elapsed_days = excluded.fsrs_elapsed_days,
                fsrs_scheduled_days = excluded.fsrs_scheduled_days,
                updated_at = excluded.updated_at;
            """
            try conn.run(sql, bindings: [
                .ulid(item.id),
                .ulid(item.notebookID),
                .text(item.itemType.rawValue),
                .text(item.bloomLevel.rawValue),
                .text(item.enrollmentStatus.rawValue),
                .text(item.stalenessStatus.rawValue),
                .text(item.promptMarkdown),
                .text(item.answerMarkdown),
                .text(choicesJSON),
                .int(item.correctChoiceIndex),
                .text(rubricJSON),
                .real(item.qualityLintScore),
                .text(lintIssuesJSON),
                .ulid(item.siblingGroupID),
                .int(item.fsrs.state.rawValue),
                .real(item.fsrs.difficulty),
                .real(item.fsrs.stability),
                .date(item.fsrs.dueAt),
                .date(item.fsrs.lastReviewAt),
                .int(item.fsrs.reps),
                .int(item.fsrs.lapses),
                .real(item.fsrs.elapsedDays),
                .real(item.fsrs.scheduledDays),
                .date(item.createdAt),
                .date(item.updatedAt)
            ])

            try conn.run("DELETE FROM study_item_concepts WHERE study_item_id = ?;", bindings: [.ulid(item.id)])
            for (pos, conceptID) in item.conceptIDs.enumerated() {
                try conn.run(
                    """
                    INSERT OR IGNORE INTO study_item_concepts (study_item_id, concept_id, position)
                    VALUES (?, ?, ?);
                    """,
                    bindings: [.ulid(item.id), .ulid(conceptID), .int(pos)]
                )
            }

            try conn.run("DELETE FROM study_item_anchors WHERE study_item_id = ?;", bindings: [.ulid(item.id)])
            for (pos, anchorID) in item.anchorIDs.enumerated() {
                try conn.run(
                    """
                    INSERT OR IGNORE INTO study_item_anchors (study_item_id, anchor_id, position)
                    VALUES (?, ?, ?);
                    """,
                    bindings: [.ulid(item.id), .ulid(anchorID), .int(pos)]
                )
            }
        }
    }

    public func fetchStudyItem(id: ULID) async throws -> StudyItem? {
        guard let row = try connection.queryOne(
            "SELECT * FROM study_items WHERE id = ?;",
            bindings: [.ulid(id)]
        ) else {
            return nil
        }
        let conceptRows = try connection.query(
            "SELECT concept_id FROM study_item_concepts WHERE study_item_id = ? ORDER BY position ASC;",
            bindings: [.ulid(id)]
        )
        let anchorRows = try connection.query(
            "SELECT anchor_id FROM study_item_anchors WHERE study_item_id = ? ORDER BY position ASC;",
            bindings: [.ulid(id)]
        )
        let conceptIDs = try conceptRows.map { try $0.ulid("concept_id") }
        let anchorIDs = try anchorRows.map { try $0.ulid("anchor_id") }
        return try decodeStudyItem(row, conceptIDs: conceptIDs, anchorIDs: anchorIDs)
    }

    public func listStudyItems(
        notebookID: ULID,
        status: EnrollmentStatus?
    ) async throws -> [StudyItem] {
        let rows: [SQLiteRow]
        if let status {
            rows = try connection.query(
                """
                SELECT * FROM study_items
                WHERE notebook_id = ? AND enrollment_status = ?
                ORDER BY fsrs_due_at ASC, created_at ASC, id ASC;
                """,
                bindings: [.ulid(notebookID), .text(status.rawValue)]
            )
        } else {
            rows = try connection.query(
                """
                SELECT * FROM study_items
                WHERE notebook_id = ?
                ORDER BY fsrs_due_at ASC, created_at ASC, id ASC;
                """,
                bindings: [.ulid(notebookID)]
            )
        }
        return try hydrateStudyItems(rows, notebookID: notebookID)
    }

    /// Idempotently appends an immutable `ReviewEvent` keyed by client ULID.
    /// Returns `true` if inserted, `false` if an event with the same `id` already exists.
    public func appendReviewEvent(_ event: ReviewEvent) async throws -> Bool {
        let sql = """
        INSERT OR IGNORE INTO review_events (
            id, study_item_id, notebook_id, reviewed_at, device_id,
            review_origin, rating, pre_confidence, outcome_binary,
            brier_error, is_hypercorrection_event, duration_ms,
            fsrs_stability_before, fsrs_stability_after,
            fsrs_difficulty_before, fsrs_difficulty_after,
            credit_fraction
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        let inserted = try connection.run(sql, bindings: [
            .ulid(event.id),
            .ulid(event.studyItemID),
            .ulid(event.notebookID),
            .date(event.reviewedAt),
            .text(event.deviceID),
            .text(event.reviewOrigin.rawValue),
            .int(event.rating.rawValue),
            .double(event.preConfidence),
            .bool(event.outcomeBinary),
            .double(event.brierError),
            .bool(event.isHypercorrectionEvent),
            .int(event.durationMs),
            .real(event.fsrsStabilityBefore),
            .real(event.fsrsStabilityAfter),
            .real(event.fsrsDifficultyBefore),
            .real(event.fsrsDifficultyAfter),
            .real(event.creditFraction)
        ])
        return inserted > 0
    }

    public func listReviewEvents(studyItemID: ULID) async throws -> [ReviewEvent] {
        let rows = try connection.query(
            """
            SELECT * FROM review_events
            WHERE study_item_id = ?
            ORDER BY reviewed_at ASC, id ASC;
            """,
            bindings: [.ulid(studyItemID)]
        )
        return try rows.map(decodeReviewEvent)
    }

    public func listReviewEvents(notebookID: ULID, since: Date?) async throws -> [ReviewEvent] {
        let rows: [SQLiteRow]
        if let since {
            rows = try connection.query(
                """
                SELECT * FROM review_events
                WHERE notebook_id = ? AND reviewed_at >= ?
                ORDER BY reviewed_at ASC, id ASC;
                """,
                bindings: [.ulid(notebookID), .date(since)]
            )
        } else {
            rows = try connection.query(
                """
                SELECT * FROM review_events
                WHERE notebook_id = ?
                ORDER BY reviewed_at ASC, id ASC;
                """,
                bindings: [.ulid(notebookID)]
            )
        }
        return try rows.map(decodeReviewEvent)
    }

    public func reviewEventExists(id: ULID) async throws -> Bool {
        let count = try connection.scalarInt64(
            "SELECT COUNT(*) FROM review_events WHERE id = ?;",
            bindings: [.ulid(id)]
        ) ?? 0
        return count > 0
    }

    // MARK: - ExamSessions & ExamAttempts

    public func upsertExamSession(_ session: ExamSession) async throws {
        let scopeJSON = try encodeJSONString(session.scopeConceptIDs)
        let sql = """
        INSERT INTO exam_sessions (
            id, notebook_id, exam_mode, scope_concept_ids_json, status,
            overall_score, session_brier_score, high_confidence_miss_count,
            created_at, completed_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            exam_mode = excluded.exam_mode,
            scope_concept_ids_json = excluded.scope_concept_ids_json,
            status = excluded.status,
            overall_score = excluded.overall_score,
            session_brier_score = excluded.session_brier_score,
            high_confidence_miss_count = excluded.high_confidence_miss_count,
            completed_at = excluded.completed_at;
        """
        try connection.run(sql, bindings: [
            .ulid(session.id),
            .ulid(session.notebookID),
            .text(session.examMode.rawValue),
            .text(scopeJSON),
            .text(session.status.rawValue),
            .double(session.overallScore),
            .double(session.sessionBrierScore),
            .int(session.highConfidenceMissCount),
            .date(session.createdAt),
            .date(session.completedAt)
        ])
    }

    public func fetchExamSession(id: ULID) async throws -> ExamSession? {
        guard let row = try connection.queryOne(
            "SELECT * FROM exam_sessions WHERE id = ?;",
            bindings: [.ulid(id)]
        ) else {
            return nil
        }
        return try decodeExamSession(row)
    }

    public func listExamSessions(notebookID: ULID) async throws -> [ExamSession] {
        let rows = try connection.query(
            "SELECT * FROM exam_sessions WHERE notebook_id = ? ORDER BY created_at DESC, id ASC;",
            bindings: [.ulid(notebookID)]
        )
        return try rows.map(decodeExamSession)
    }

    public func upsertExamAttempt(_ attempt: ExamAttempt) async throws {
        let rubricJSON = try encodeJSONString(attempt.rubricEvaluation)
        let sql = """
        INSERT INTO exam_attempts (
            id, exam_session_id, study_item_id, user_response_md,
            pre_confidence, rubric_evaluation_json, score,
            misconception_diagnosis, is_hypercorrection_event, submitted_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            user_response_md = excluded.user_response_md,
            pre_confidence = excluded.pre_confidence,
            rubric_evaluation_json = excluded.rubric_evaluation_json,
            score = excluded.score,
            misconception_diagnosis = excluded.misconception_diagnosis,
            is_hypercorrection_event = excluded.is_hypercorrection_event,
            submitted_at = excluded.submitted_at;
        """
        try connection.run(sql, bindings: [
            .ulid(attempt.id),
            .ulid(attempt.examSessionID),
            .ulid(attempt.studyItemID),
            .text(attempt.userResponseMarkdown),
            .real(attempt.preConfidence),
            .text(rubricJSON),
            .real(attempt.score),
            .text(attempt.misconceptionDiagnosis),
            .bool(attempt.isHypercorrectionEvent),
            .date(attempt.submittedAt)
        ])
    }

    public func listExamAttempts(examSessionID: ULID) async throws -> [ExamAttempt] {
        let rows = try connection.query(
            "SELECT * FROM exam_attempts WHERE exam_session_id = ? ORDER BY submitted_at ASC, id ASC;",
            bindings: [.ulid(examSessionID)]
        )
        return try rows.map(decodeExamAttempt)
    }

    // MARK: - LLMRuns & PromptCache

    public func upsertLLMRun(_ run: LLMRun) async throws {
        let usageJSON = try run.usage.map { try encodeJSONString($0) }
        let sql = """
        INSERT INTO llm_runs (
            id, notebook_id, provider_kind, model_id, status, last_seq,
            usage_json, prompt_summary, error_message, started_at, completed_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            model_id = excluded.model_id,
            status = excluded.status,
            last_seq = excluded.last_seq,
            usage_json = excluded.usage_json,
            prompt_summary = excluded.prompt_summary,
            error_message = excluded.error_message,
            completed_at = excluded.completed_at;
        """
        try connection.run(sql, bindings: [
            .ulid(run.id),
            .ulid(run.notebookID),
            .text(run.providerKind.rawValue),
            .text(run.modelID),
            .text(run.status.rawValue),
            .int(run.lastSeq),
            .text(usageJSON),
            .text(run.promptSummary),
            .text(run.errorMessage),
            .date(run.startedAt),
            .date(run.completedAt)
        ])
    }

    public func fetchLLMRun(id: ULID) async throws -> LLMRun? {
        guard let row = try connection.queryOne(
            "SELECT * FROM llm_runs WHERE id = ?;",
            bindings: [.ulid(id)]
        ) else {
            return nil
        }
        return try decodeLLMRun(row)
    }

    public func listLLMRuns(notebookID: ULID) async throws -> [LLMRun] {
        let rows = try connection.query(
            "SELECT * FROM llm_runs WHERE notebook_id = ? ORDER BY started_at DESC, id ASC;",
            bindings: [.ulid(notebookID)]
        )
        return try rows.map(decodeLLMRun)
    }

    public func lookupPromptCache(
        contentSHA256: String,
        templateVersion: String,
        schemaVersion: String
    ) async throws -> PromptCacheEntry? {
        guard let row = try connection.queryOne(
            """
            SELECT * FROM prompt_cache
            WHERE content_sha256 = ? AND template_version = ? AND schema_version = ?;
            """,
            bindings: [.text(contentSHA256), .text(templateVersion), .text(schemaVersion)]
        ) else {
            return nil
        }

        let now = Date()
        try connection.run(
            """
            UPDATE prompt_cache
            SET last_hit_at = ?
            WHERE content_sha256 = ? AND template_version = ? AND schema_version = ?;
            """,
            bindings: [.date(now), .text(contentSHA256), .text(templateVersion), .text(schemaVersion)]
        )

        var entry = try decodePromptCacheEntry(row)
        entry.lastHitAt = now
        return entry
    }

    public func savePromptCache(_ entry: PromptCacheEntry) async throws {
        let sql = """
        INSERT INTO prompt_cache (
            content_sha256, template_version, schema_version,
            provider_kind, model_id, result_json, created_at, last_hit_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(content_sha256, template_version, schema_version) DO UPDATE SET
            provider_kind = excluded.provider_kind,
            model_id = excluded.model_id,
            result_json = excluded.result_json,
            last_hit_at = excluded.last_hit_at;
        """
        try connection.run(sql, bindings: [
            .text(entry.contentSHA256),
            .text(entry.templateVersion),
            .text(entry.schemaVersion),
            .text(entry.providerKind.rawValue),
            .text(entry.modelID),
            .blob(entry.resultJSON),
            .date(entry.createdAt),
            .date(entry.lastHitAt)
        ])
    }

    // MARK: - Durability & Memory Lifecycle

    public func exportJSONLBackup(to directoryURL: URL) async throws {
        _ = try await exportJSONLBackupWithSummary(to: directoryURL)
    }

    /// Exports all `ReviewEvent` and `StudyItem` rows append-only/idempotently and returns counts.
    @discardableResult
    public func exportJSONLBackupWithSummary(to directoryURL: URL) async throws -> VaultBackupResult {
        let reviewRows = try connection.query(
            "SELECT * FROM review_events ORDER BY reviewed_at ASC, id ASC;"
        )
        let reviewEvents = try reviewRows.map(decodeReviewEvent)

        let studyRows = try connection.query(
            "SELECT * FROM study_items ORDER BY created_at ASC, id ASC;"
        )
        let studyItems = try hydrateStudyItems(studyRows, notebookID: nil)

        return try backupExporter.export(
            reviewEvents: reviewEvents,
            studyItems: studyItems,
            to: directoryURL
        )
    }

    public func shrinkMemory() async {
        connection.shrinkMemory()
    }

    // MARK: - Private Encoding / Decoding Helpers

    private func insertOrUpdateGraphEdge(_ edge: GraphEdge, on conn: SQLiteConnection) throws {
        let sql = """
        INSERT INTO graph_edges (
            id, notebook_id, from_node_type, from_node_id, to_node_type, to_node_id,
            edge_type, weight, provenance, status, confidence,
            evidence_anchor_id, rationale, created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            weight = excluded.weight,
            provenance = excluded.provenance,
            status = excluded.status,
            confidence = excluded.confidence,
            evidence_anchor_id = excluded.evidence_anchor_id,
            rationale = excluded.rationale,
            updated_at = excluded.updated_at;
        """
        try conn.run(sql, bindings: [
            .ulid(edge.id),
            .ulid(edge.notebookID),
            .text(edge.from.kind.rawValue),
            .ulid(edge.from.id),
            .text(edge.to.kind.rawValue),
            .ulid(edge.to.id),
            .text(edge.edgeType.rawValue),
            .real(edge.weight),
            .text(edge.provenance.rawValue),
            .text(edge.status.rawValue),
            .double(edge.confidence),
            .ulid(edge.evidenceAnchorID),
            .text(edge.rationale),
            .date(edge.createdAt),
            .date(edge.updatedAt)
        ])
    }

    private func hydrateStudyItems(_ rows: [SQLiteRow], notebookID: ULID?) throws -> [StudyItem] {
        guard !rows.isEmpty else { return [] }

        let conceptRows: [SQLiteRow]
        let anchorRows: [SQLiteRow]
        if let notebookID {
            conceptRows = try connection.query(
                """
                SELECT sic.study_item_id, sic.concept_id
                FROM study_item_concepts sic
                INNER JOIN study_items si ON si.id = sic.study_item_id
                WHERE si.notebook_id = ?
                ORDER BY sic.position ASC;
                """,
                bindings: [.ulid(notebookID)]
            )
            anchorRows = try connection.query(
                """
                SELECT sia.study_item_id, sia.anchor_id
                FROM study_item_anchors sia
                INNER JOIN study_items si ON si.id = sia.study_item_id
                WHERE si.notebook_id = ?
                ORDER BY sia.position ASC;
                """,
                bindings: [.ulid(notebookID)]
            )
        } else {
            conceptRows = try connection.query(
                "SELECT study_item_id, concept_id FROM study_item_concepts ORDER BY position ASC;"
            )
            anchorRows = try connection.query(
                "SELECT study_item_id, anchor_id FROM study_item_anchors ORDER BY position ASC;"
            )
        }

        var conceptsByItem: [ULID: [ULID]] = [:]
        for row in conceptRows {
            let itemID = try row.ulid("study_item_id")
            let conceptID = try row.ulid("concept_id")
            conceptsByItem[itemID, default: []].append(conceptID)
        }

        var anchorsByItem: [ULID: [ULID]] = [:]
        for row in anchorRows {
            let itemID = try row.ulid("study_item_id")
            let anchorID = try row.ulid("anchor_id")
            anchorsByItem[itemID, default: []].append(anchorID)
        }

        return try rows.map { row in
            let itemID = try row.ulid("id")
            return try decodeStudyItem(
                row,
                conceptIDs: conceptsByItem[itemID] ?? [],
                anchorIDs: anchorsByItem[itemID] ?? []
            )
        }
    }

    private func encodeJSONString<T: Encodable>(_ value: T) throws -> String {
        do {
            let data = try encoder.encode(value)
            return String(decoding: data, as: UTF8.self)
        } catch {
            throw StorageError.corruptedData(
                message: "Failed to encode \(T.self) as JSON: \(error.localizedDescription)"
            )
        }
    }

    private func decodeProject(_ row: SQLiteRow) throws -> Project {
        Project(
            id: try row.ulid("id"),
            slug: try row.string("slug"),
            name: try row.string("name"),
            summary: try row.string("summary"),
            iconName: try row.string("icon_name"),
            accentColorHex: try row.string("accent_color_hex"),
            isArchived: try row.bool("is_archived"),
            sortOrder: try row.int("sort_order"),
            createdAt: try row.date("created_at"),
            updatedAt: try row.date("updated_at")
        )
    }

    private func decodeNotebook(_ row: SQLiteRow) throws -> Notebook {
        Notebook(
            id: try row.ulid("id"),
            projectID: try row.optionalULID("project_id"),
            slug: try row.string("slug"),
            title: try row.string("title"),
            summary: try row.string("summary"),
            iconName: try row.string("icon_name"),
            accentColorHex: try row.string("accent_color_hex"),
            vaultRelPath: try row.string("vault_rel_path"),
            defaultTargetRetention: try row.double("default_target_retention"),
            dailyNewCardLimit: try row.int("daily_new_card_limit"),
            strictGroundingMode: try row.rawEnum("strict_grounding_mode", as: StrictGroundingMode.self),
            includeUserNotesInRAG: try row.bool("include_user_notes_in_rag"),
            createdAt: try row.date("created_at"),
            updatedAt: try row.date("updated_at")
        )
    }

    private func decodeConversation(_ row: SQLiteRow) throws -> Conversation {
        Conversation(
            id: try row.ulid("id"),
            notebookID: try row.ulid("notebook_id"),
            projectID: try row.optionalULID("project_id"),
            title: try row.string("title"),
            providerKind: try row.rawEnum("provider_kind", as: ProviderKind.self),
            modelID: try row.optionalString("model_id"),
            groundingMode: try row.rawEnum("grounding_mode", as: GroundingMode.self),
            selectedSourceIDs: try row.json("selected_source_ids_json", as: [ULID].self, decoder: decoder),
            providerSessionID: try row.optionalString("provider_session_id"),
            isPinned: try row.bool("is_pinned"),
            messageCount: try row.int("message_count"),
            lastMessagePreview: try row.string("last_message_preview"),
            createdAt: try row.date("created_at"),
            updatedAt: try row.date("updated_at")
        )
    }

    private func decodeConversationMessage(_ row: SQLiteRow) throws -> ConversationMessage {
        ConversationMessage(
            id: try row.ulid("id"),
            conversationID: try row.ulid("conversation_id"),
            role: try row.rawEnum("role", as: ConversationRole.self),
            contentMarkdown: try row.string("content_md"),
            groundingMode: try row.rawEnum("grounding_mode", as: GroundingMode.self),
            providerLabel: try row.string("provider_label"),
            railLatencyMs: try row.optionalInt("rail_latency_ms"),
            totalLatencyMs: try row.optionalInt("total_latency_ms"),
            retrievedChips: try row.json("retrieved_chips_json", as: [CitationChip].self, decoder: decoder),
            verifiedCitations: try row.json("verified_citations_json", as: [CitationChip].self, decoder: decoder),
            warningMessage: try row.optionalString("warning_message"),
            createdAt: try row.date("created_at")
        )
    }

    private static func makeMessagePreview(from markdown: String, maxLength: Int = 140) -> String {
        let singleLine = markdown
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard singleLine.count > maxLength else {
            return singleLine
        }
        let endIndex = singleLine.index(singleLine.startIndex, offsetBy: maxLength)
        let prefix = String(singleLine[..<endIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix + "…"
    }

    private func decodeSource(_ row: SQLiteRow) throws -> Source {
        Source(
            id: try row.ulid("id"),
            notebookID: try row.ulid("notebook_id"),
            canonicalURL: try row.string("canonical_url"),
            title: try row.string("title"),
            sourceType: try row.rawEnum("source_type", as: SourceType.self),
            trustTier: try row.rawEnum("trust_tier", as: CorpusTrustTier.self),
            versionMode: try row.rawEnum("version_mode", as: VersionMode.self),
            pinnedRef: try row.optionalString("pinned_ref"),
            currentSnapshotID: try row.optionalULID("current_snapshot_id"),
            etag: try row.optionalString("etag"),
            lastModified: try row.optionalString("last_modified"),
            status: try row.rawEnum("status", as: SourceStatus.self),
            isSelectedForQA: try row.bool("is_selected_for_qa"),
            extractionTier: try row.optionalIntEnum("extraction_tier", as: ExtractionTier.self),
            createdAt: try row.date("created_at"),
            updatedAt: try row.date("updated_at")
        )
    }

    private func decodeWatchPolicy(_ row: SQLiteRow) throws -> WatchPolicy {
        WatchPolicy(
            id: try row.ulid("id"),
            sourceID: try row.ulid("source_id"),
            enabled: try row.bool("enabled"),
            cadence: try row.rawEnum("cadence", as: WatchCadence.self),
            lastPingedAt: try row.optionalDate("last_pinged_at"),
            lastChangedAt: try row.optionalDate("last_changed_at"),
            autoPromoteChildPages: try row.bool("auto_promote_child_pages"),
            consecutiveErrors: try row.int("consecutive_errors"),
            notifyImmediately: try row.bool("notify_immediately")
        )
    }

    private func decodeSnapshot(_ row: SQLiteRow) throws -> SourceSnapshot {
        SourceSnapshot(
            id: try row.ulid("id"),
            sourceID: try row.ulid("source_id"),
            versionSeq: try row.int("version_seq"),
            contentSHA256: try row.string("content_sha256"),
            sectionHashes: try row.json("section_hashes_json", as: [String: String].self, decoder: decoder),
            markdownRelPath: try row.string("markdown_rel_path"),
            rawArtifactRelPath: try row.optionalString("raw_artifact_rel_path"),
            diffSummary: try row.optionalJSON("diff_summary_json", as: SnapshotDiffSummary.self, decoder: decoder),
            fetchedAt: try row.date("fetched_at")
        )
    }

    private func decodeAnchor(_ row: SQLiteRow) throws -> SourceAnchor {
        SourceAnchor(
            id: try row.ulid("id"),
            sourceID: try row.ulid("source_id"),
            snapshotID: try row.ulid("snapshot_id"),
            headingPath: try row.string("heading_path"),
            quoteExact: try row.string("quote_exact"),
            quotePrefix: try row.string("quote_prefix"),
            quoteSuffix: try row.string("quote_suffix"),
            charStart: try row.int("char_start"),
            charEnd: try row.int("char_end"),
            pageNumber: try row.optionalInt("page_number"),
            anchorStatus: try row.rawEnum("anchor_status", as: AnchorStatus.self),
            lastSimilarity: try row.double("last_similarity"),
            previousQuoteExact: try row.optionalString("previous_quote_exact"),
            updatedAt: try row.date("updated_at")
        )
    }

    private func decodeCrawlJob(_ row: SQLiteRow) throws -> CrawlJob {
        CrawlJob(
            id: try row.ulid("id"),
            notebookID: try row.ulid("notebook_id"),
            seedURLs: try row.json("seed_urls_json", as: [String].self, decoder: decoder),
            mode: try row.rawEnum("mode", as: CrawlMode.self),
            maxDepth: try row.int("max_depth"),
            maxPages: try row.int("max_pages"),
            maxResponseBytes: try row.int("max_response_bytes"),
            maxTotalBytes: try row.int("max_total_bytes"),
            domainRules: try row.json("domain_rules_json", as: CrawlDomainRules.self, decoder: decoder),
            relevanceThreshold: try row.double("relevance_threshold"),
            status: try row.rawEnum("status", as: CrawlJobStatus.self),
            pagesFetched: try row.int("pages_fetched"),
            pagesStaged: try row.int("pages_staged"),
            pagesFiltered: try row.int("pages_filtered"),
            errorSummary: try row.optionalString("error_summary"),
            createdAt: try row.date("created_at"),
            completedAt: try row.optionalDate("completed_at")
        )
    }

    private func decodeCrawlCandidate(_ row: SQLiteRow) throws -> CrawlCandidate {
        CrawlCandidate(
            id: try row.ulid("id"),
            crawlJobID: try row.optionalULID("crawl_job_id"),
            notebookID: try row.ulid("notebook_id"),
            canonicalURL: try row.string("canonical_url"),
            title: try row.string("title"),
            snippet: try row.string("snippet"),
            previewMarkdownRelPath: try row.optionalString("preview_markdown_rel_path"),
            wordCount: try row.int("word_count"),
            simhash64: try row.uint64("simhash_64"),
            contentSHA256: try row.string("content_sha256"),
            relevanceScore: try row.double("relevance_score"),
            matchedConceptIDs: try row.json("matched_concept_ids_json", as: [ULID].self, decoder: decoder),
            triageStatus: try row.rawEnum("triage_status", as: TriageStatus.self),
            extractionTier: try row.intEnum("extraction_tier", as: ExtractionTier.self),
            needsManualCaptureReason: try row.optionalString("needs_manual_capture_reason"),
            discoveredAt: try row.date("discovered_at"),
            triagedAt: try row.optionalDate("triaged_at")
        )
    }

    private func decodeNote(_ row: SQLiteRow) throws -> Note {
        Note(
            id: try row.ulid("id"),
            notebookID: try row.ulid("notebook_id"),
            fileRelPath: try row.string("file_rel_path"),
            title: try row.string("title"),
            noteType: try row.rawEnum("note_type", as: NoteType.self),
            conceptIDs: try row.json("concept_ids_json", as: [ULID].self, decoder: decoder),
            bodySHA256: try row.string("body_sha256"),
            stalenessStatus: try row.rawEnum("staleness_status", as: StalenessStatus.self),
            isStarred: try row.bool("is_starred"),
            createdAt: try row.date("created_at"),
            updatedAt: try row.date("updated_at")
        )
    }

    private func decodeConcept(_ row: SQLiteRow) throws -> Concept {
        Concept(
            id: try row.ulid("id"),
            notebookID: try row.ulid("notebook_id"),
            slug: try row.string("slug"),
            canonicalName: try row.string("canonical_name"),
            aliases: try row.json("aliases_json", as: [String].self, decoder: decoder),
            summary: try row.string("summary"),
            primaryNoteID: try row.optionalULID("primary_note_id"),
            status: try row.rawEnum("status", as: ConceptStatus.self),
            cachedRetrievability: try row.double("cached_retrievability"),
            cachedMedianStability: try row.double("cached_median_stability"),
            cachedTransferScore: try row.optionalDouble("cached_transfer_score"),
            cachedMasteryState: try row.rawEnum("cached_mastery_state", as: MasteryState.self),
            activeItemCount: try row.int("active_item_count"),
            dueItemCount: try row.int("due_item_count"),
            leechItemCount: try row.int("leech_item_count"),
            hasStaleAnchors: try row.bool("has_stale_anchors"),
            hasCalibrationWarning: try row.bool("has_calibration_warning"),
            updatedAt: try row.date("updated_at")
        )
    }

    private func decodeGraphEdge(_ row: SQLiteRow) throws -> GraphEdge {
        GraphEdge(
            id: try row.ulid("id"),
            notebookID: try row.ulid("notebook_id"),
            from: GraphNodeRef(
                kind: try row.rawEnum("from_node_type", as: GraphNodeKind.self),
                id: try row.ulid("from_node_id")
            ),
            to: GraphNodeRef(
                kind: try row.rawEnum("to_node_type", as: GraphNodeKind.self),
                id: try row.ulid("to_node_id")
            ),
            edgeType: try row.rawEnum("edge_type", as: GraphEdgeType.self),
            weight: try row.double("weight"),
            provenance: try row.rawEnum("provenance", as: EdgeProvenance.self),
            status: try row.rawEnum("status", as: SuggestionStatus.self),
            confidence: try row.optionalDouble("confidence"),
            evidenceAnchorID: try row.optionalULID("evidence_anchor_id"),
            rationale: try row.optionalString("rationale"),
            createdAt: try row.date("created_at"),
            updatedAt: try row.date("updated_at")
        )
    }

    private func decodeStudyItem(
        _ row: SQLiteRow,
        conceptIDs: [ULID],
        anchorIDs: [ULID]
    ) throws -> StudyItem {
        let fsrs = FSRSState(
            state: try row.intEnum("fsrs_state", as: FSRSCardState.self),
            difficulty: try row.double("fsrs_difficulty"),
            stability: try row.double("fsrs_stability"),
            dueAt: try row.date("fsrs_due_at"),
            lastReviewAt: try row.optionalDate("fsrs_last_review_at"),
            reps: try row.int("fsrs_reps"),
            lapses: try row.int("fsrs_lapses"),
            elapsedDays: try row.double("fsrs_elapsed_days"),
            scheduledDays: try row.double("fsrs_scheduled_days")
        )
        return StudyItem(
            id: try row.ulid("id"),
            notebookID: try row.ulid("notebook_id"),
            itemType: try row.rawEnum("item_type", as: StudyItemType.self),
            bloomLevel: try row.rawEnum("bloom_level", as: BloomLevel.self),
            enrollmentStatus: try row.rawEnum("enrollment_status", as: EnrollmentStatus.self),
            stalenessStatus: try row.rawEnum("staleness_status", as: StalenessStatus.self),
            promptMarkdown: try row.string("prompt_md"),
            answerMarkdown: try row.string("answer_md"),
            choices: try row.optionalJSON("choices_json", as: [String].self, decoder: decoder),
            correctChoiceIndex: try row.optionalInt("correct_choice_index"),
            rubric: try row.optionalJSON("rubric_json", as: [RubricCriterion].self, decoder: decoder),
            qualityLintScore: try row.double("quality_lint_score"),
            qualityLintIssues: try row.json("quality_lint_issues_json", as: [QualityLintIssue].self, decoder: decoder),
            siblingGroupID: try row.optionalULID("sibling_group_id"),
            conceptIDs: conceptIDs,
            anchorIDs: anchorIDs,
            fsrs: fsrs,
            createdAt: try row.date("created_at"),
            updatedAt: try row.date("updated_at")
        )
    }

    private func decodeReviewEvent(_ row: SQLiteRow) throws -> ReviewEvent {
        ReviewEvent(
            id: try row.ulid("id"),
            studyItemID: try row.ulid("study_item_id"),
            notebookID: try row.ulid("notebook_id"),
            reviewedAt: try row.date("reviewed_at"),
            deviceID: try row.string("device_id"),
            reviewOrigin: try row.rawEnum("review_origin", as: ReviewOrigin.self),
            rating: try row.intEnum("rating", as: ReviewRating.self),
            preConfidence: try row.optionalDouble("pre_confidence"),
            durationMs: try row.int("duration_ms"),
            fsrsStabilityBefore: try row.double("fsrs_stability_before"),
            fsrsStabilityAfter: try row.double("fsrs_stability_after"),
            fsrsDifficultyBefore: try row.double("fsrs_difficulty_before"),
            fsrsDifficultyAfter: try row.double("fsrs_difficulty_after"),
            creditFraction: try row.double("credit_fraction")
        )
    }

    private func decodeExamSession(_ row: SQLiteRow) throws -> ExamSession {
        ExamSession(
            id: try row.ulid("id"),
            notebookID: try row.ulid("notebook_id"),
            examMode: try row.rawEnum("exam_mode", as: ExamMode.self),
            scopeConceptIDs: try row.json("scope_concept_ids_json", as: [ULID].self, decoder: decoder),
            status: try row.rawEnum("status", as: ExamSessionStatus.self),
            overallScore: try row.optionalDouble("overall_score"),
            sessionBrierScore: try row.optionalDouble("session_brier_score"),
            highConfidenceMissCount: try row.int("high_confidence_miss_count"),
            createdAt: try row.date("created_at"),
            completedAt: try row.optionalDate("completed_at")
        )
    }

    private func decodeExamAttempt(_ row: SQLiteRow) throws -> ExamAttempt {
        ExamAttempt(
            id: try row.ulid("id"),
            examSessionID: try row.ulid("exam_session_id"),
            studyItemID: try row.ulid("study_item_id"),
            userResponseMarkdown: try row.string("user_response_md"),
            preConfidence: try row.double("pre_confidence"),
            rubricEvaluation: try row.json("rubric_evaluation_json", as: [RubricCriterionGrade].self, decoder: decoder),
            score: try row.double("score"),
            misconceptionDiagnosis: try row.optionalString("misconception_diagnosis"),
            isHypercorrectionEvent: try row.bool("is_hypercorrection_event"),
            submittedAt: try row.date("submitted_at")
        )
    }

    private func decodeLLMRun(_ row: SQLiteRow) throws -> LLMRun {
        LLMRun(
            id: try row.ulid("id"),
            notebookID: try row.ulid("notebook_id"),
            providerKind: try row.rawEnum("provider_kind", as: ProviderKind.self),
            modelID: try row.string("model_id"),
            status: try row.rawEnum("status", as: LLMRunStatus.self),
            lastSeq: try row.int("last_seq"),
            usage: try row.optionalJSON("usage_json", as: TokenUsage.self, decoder: decoder),
            promptSummary: try row.optionalString("prompt_summary"),
            errorMessage: try row.optionalString("error_message"),
            startedAt: try row.date("started_at"),
            completedAt: try row.optionalDate("completed_at")
        )
    }

    private func decodePromptCacheEntry(_ row: SQLiteRow) throws -> PromptCacheEntry {
        PromptCacheEntry(
            contentSHA256: try row.string("content_sha256"),
            templateVersion: try row.string("template_version"),
            schemaVersion: try row.string("schema_version"),
            providerKind: try row.rawEnum("provider_kind", as: ProviderKind.self),
            modelID: try row.string("model_id"),
            resultJSON: try row.data("result_json"),
            createdAt: try row.date("created_at"),
            lastHitAt: try row.date("last_hit_at")
        )
    }

    private static func normalizedHost(fromURLString raw: String) -> String? {
        if let host = URL(string: raw)?.host, !host.isEmpty {
            return normalizeHostToken(host)
        }
        return nil
    }

    private static func normalizeHostToken(_ host: String) -> String {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let parsedHost = URL(string: trimmed)?.host, !parsedHost.isEmpty {
            return parsedHost.lowercased()
        }
        return trimmed
    }

    // MARK: - Schema Migrations (Zero Derived Vectors / Binding Reconciliation #1)

    private static func migrateIfNeeded(connection: SQLiteConnection) throws {
        var version = try connection.userVersion()
        if version > currentSchemaVersion {
            throw StorageError.migrationFailed(
                version: version,
                message: "Database schema version \(version) is newer than supported version \(currentSchemaVersion)"
            )
        }
        if version < 1 {
            do {
                try connection.inTransaction { conn in
                    try conn.execute(schemaV1SQL)
                    try conn.setUserVersion(1)
                }
                version = 1
            } catch let storageError as StorageError {
                throw StorageError.migrationFailed(
                    version: 1,
                    message: storageError.errorDescription ?? "Unknown schema v1 error"
                )
            }
        }
        if version < 2 {
            do {
                try connection.inTransaction { conn in
                    try conn.execute(schemaV2TablesSQL)
                    let notebookColumns = try conn.query("PRAGMA table_info(notebooks);")
                    let hasProjectID = try notebookColumns.contains { try $0.string("name") == "project_id" }
                    if !hasProjectID {
                        try conn.execute(
                            "ALTER TABLE notebooks ADD COLUMN project_id TEXT REFERENCES projects(id) ON DELETE SET NULL;"
                        )
                    }
                    try conn.execute(
                        "CREATE INDEX IF NOT EXISTS idx_notebooks_project ON notebooks(project_id, created_at ASC);"
                    )
                    try conn.setUserVersion(2)
                }
                version = 2
            } catch let storageError as StorageError {
                throw StorageError.migrationFailed(
                    version: 2,
                    message: storageError.errorDescription ?? "Unknown schema v2 error"
                )
            }
        }
        if version < 3 {
            do {
                try connection.inTransaction { conn in
                    let notebookColumns = try conn.query("PRAGMA table_info(notebooks);")
                    let existingColumnNames = Set(try notebookColumns.map { try $0.string("name") })
                    if !existingColumnNames.contains("summary") {
                        try conn.execute(
                            "ALTER TABLE notebooks ADD COLUMN summary TEXT NOT NULL DEFAULT '';"
                        )
                    }
                    if !existingColumnNames.contains("icon_name") {
                        try conn.execute(
                            "ALTER TABLE notebooks ADD COLUMN icon_name TEXT NOT NULL DEFAULT 'folder';"
                        )
                    }
                    if !existingColumnNames.contains("accent_color_hex") {
                        try conn.execute(
                            "ALTER TABLE notebooks ADD COLUMN accent_color_hex TEXT NOT NULL DEFAULT '#3B82F6';"
                        )
                    }

                    // Inherit visual Project metadata (icon_name, accent_color_hex, summary) from legacy
                    // `projects` rows for existing notebooks that still have default icon_name = 'folder'.
                    try conn.execute(
                        """
                        UPDATE notebooks
                        SET
                            icon_name = COALESCE(
                                (SELECT p.icon_name FROM projects p WHERE p.id = notebooks.project_id),
                                icon_name
                            ),
                            accent_color_hex = COALESCE(
                                (SELECT p.accent_color_hex FROM projects p WHERE p.id = notebooks.project_id),
                                accent_color_hex
                            ),
                            summary = CASE
                                WHEN summary = '' THEN COALESCE(
                                    (SELECT p.summary FROM projects p WHERE p.id = notebooks.project_id),
                                    summary
                                )
                                ELSE summary
                            END
                        WHERE project_id IS NOT NULL
                          AND icon_name = 'folder'
                          AND EXISTS (SELECT 1 FROM projects p WHERE p.id = notebooks.project_id);
                        """
                    )
                    try conn.setUserVersion(3)
                }
            } catch let storageError as StorageError {
                throw StorageError.migrationFailed(
                    version: 3,
                    message: storageError.errorDescription ?? "Unknown schema v3 error"
                )
            }
        }
    }

    private static let schemaV2TablesSQL = """
    CREATE TABLE IF NOT EXISTS projects (
        id TEXT PRIMARY KEY,
        slug TEXT NOT NULL UNIQUE,
        name TEXT NOT NULL,
        summary TEXT NOT NULL DEFAULT '',
        icon_name TEXT NOT NULL DEFAULT 'folder',
        accent_color_hex TEXT NOT NULL DEFAULT '#3B82F6',
        is_archived INTEGER NOT NULL DEFAULT 0,
        sort_order INTEGER NOT NULL DEFAULT 0,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_projects_sort ON projects(is_archived, sort_order, created_at);

    CREATE TABLE IF NOT EXISTS conversations (
        id TEXT PRIMARY KEY,
        notebook_id TEXT NOT NULL REFERENCES notebooks(id) ON DELETE CASCADE,
        project_id TEXT REFERENCES projects(id) ON DELETE SET NULL,
        title TEXT NOT NULL,
        provider_kind TEXT NOT NULL,
        model_id TEXT,
        grounding_mode TEXT NOT NULL,
        selected_source_ids_json TEXT NOT NULL DEFAULT '[]',
        provider_session_id TEXT,
        is_pinned INTEGER NOT NULL DEFAULT 0,
        message_count INTEGER NOT NULL DEFAULT 0,
        last_message_preview TEXT NOT NULL DEFAULT '',
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_conversations_notebook ON conversations(notebook_id, is_pinned DESC, updated_at DESC);
    CREATE INDEX IF NOT EXISTS idx_conversations_project ON conversations(project_id, is_pinned DESC, updated_at DESC);
    CREATE INDEX IF NOT EXISTS idx_conversations_updated ON conversations(updated_at DESC);

    CREATE TABLE IF NOT EXISTS conversation_messages (
        id TEXT PRIMARY KEY,
        conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
        role TEXT NOT NULL,
        content_md TEXT NOT NULL,
        grounding_mode TEXT NOT NULL,
        provider_label TEXT NOT NULL DEFAULT '',
        rail_latency_ms INTEGER,
        total_latency_ms INTEGER,
        retrieved_chips_json TEXT NOT NULL DEFAULT '[]',
        verified_citations_json TEXT NOT NULL DEFAULT '[]',
        warning_message TEXT,
        created_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_conversation_messages_conv ON conversation_messages(conversation_id, created_at ASC, id ASC);
    """

    private static let schemaV1SQL = """
    CREATE TABLE IF NOT EXISTS notebooks (
        id TEXT PRIMARY KEY,
        slug TEXT NOT NULL UNIQUE,
        title TEXT NOT NULL,
        vault_rel_path TEXT NOT NULL,
        default_target_retention REAL NOT NULL,
        daily_new_card_limit INTEGER NOT NULL,
        strict_grounding_mode TEXT NOT NULL,
        include_user_notes_in_rag INTEGER NOT NULL DEFAULT 0,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );

    CREATE TABLE IF NOT EXISTS sources (
        id TEXT PRIMARY KEY,
        notebook_id TEXT NOT NULL REFERENCES notebooks(id) ON DELETE CASCADE,
        canonical_url TEXT NOT NULL,
        title TEXT NOT NULL,
        source_type TEXT NOT NULL,
        trust_tier TEXT NOT NULL,
        version_mode TEXT NOT NULL,
        pinned_ref TEXT,
        current_snapshot_id TEXT,
        etag TEXT,
        last_modified TEXT,
        status TEXT NOT NULL,
        is_selected_for_qa INTEGER NOT NULL DEFAULT 1,
        extraction_tier INTEGER,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_sources_notebook ON sources(notebook_id);
    CREATE INDEX IF NOT EXISTS idx_sources_notebook_selected ON sources(notebook_id, is_selected_for_qa);

    CREATE TABLE IF NOT EXISTS watch_policies (
        id TEXT PRIMARY KEY,
        source_id TEXT NOT NULL UNIQUE REFERENCES sources(id) ON DELETE CASCADE,
        enabled INTEGER NOT NULL DEFAULT 1,
        cadence TEXT NOT NULL,
        last_pinged_at REAL,
        last_changed_at REAL,
        auto_promote_child_pages INTEGER NOT NULL DEFAULT 0,
        consecutive_errors INTEGER NOT NULL DEFAULT 0,
        notify_immediately INTEGER NOT NULL DEFAULT 0
    );

    CREATE TABLE IF NOT EXISTS source_snapshots (
        id TEXT PRIMARY KEY,
        source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
        version_seq INTEGER NOT NULL,
        content_sha256 TEXT NOT NULL,
        section_hashes_json TEXT NOT NULL,
        markdown_rel_path TEXT NOT NULL,
        raw_artifact_rel_path TEXT,
        diff_summary_json TEXT,
        fetched_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_source_snapshots_source ON source_snapshots(source_id, version_seq);

    CREATE TABLE IF NOT EXISTS source_anchors (
        id TEXT PRIMARY KEY,
        source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
        snapshot_id TEXT NOT NULL REFERENCES source_snapshots(id) ON DELETE CASCADE,
        heading_path TEXT NOT NULL,
        quote_exact TEXT NOT NULL,
        quote_prefix TEXT NOT NULL,
        quote_suffix TEXT NOT NULL,
        char_start INTEGER NOT NULL,
        char_end INTEGER NOT NULL,
        page_number INTEGER,
        anchor_status TEXT NOT NULL,
        last_similarity REAL NOT NULL,
        previous_quote_exact TEXT,
        updated_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_source_anchors_source ON source_anchors(source_id);
    CREATE INDEX IF NOT EXISTS idx_source_anchors_snapshot ON source_anchors(snapshot_id);
    CREATE INDEX IF NOT EXISTS idx_source_anchors_status ON source_anchors(anchor_status);

    CREATE TRIGGER IF NOT EXISTS trg_source_snapshots_retention_guard
    BEFORE DELETE ON source_snapshots
    BEGIN
        SELECT RAISE(ABORT, 'Snapshot retention guard: cannot delete snapshot while referencing anchors are stale_pending_review or source_removed')
        WHERE EXISTS (
            SELECT 1 FROM source_anchors
            WHERE snapshot_id = OLD.id
              AND anchor_status IN ('stale_pending_review', 'source_removed')
        );
    END;

    CREATE TABLE IF NOT EXISTS crawl_jobs (
        id TEXT PRIMARY KEY,
        notebook_id TEXT NOT NULL REFERENCES notebooks(id) ON DELETE CASCADE,
        seed_urls_json TEXT NOT NULL,
        mode TEXT NOT NULL,
        max_depth INTEGER NOT NULL,
        max_pages INTEGER NOT NULL,
        max_response_bytes INTEGER NOT NULL,
        max_total_bytes INTEGER NOT NULL,
        domain_rules_json TEXT NOT NULL,
        relevance_threshold REAL NOT NULL,
        status TEXT NOT NULL,
        pages_fetched INTEGER NOT NULL DEFAULT 0,
        pages_staged INTEGER NOT NULL DEFAULT 0,
        pages_filtered INTEGER NOT NULL DEFAULT 0,
        error_summary TEXT,
        created_at REAL NOT NULL,
        completed_at REAL
    );
    CREATE INDEX IF NOT EXISTS idx_crawl_jobs_notebook ON crawl_jobs(notebook_id);

    CREATE TABLE IF NOT EXISTS crawl_candidates (
        id TEXT PRIMARY KEY,
        crawl_job_id TEXT REFERENCES crawl_jobs(id) ON DELETE SET NULL,
        notebook_id TEXT NOT NULL REFERENCES notebooks(id) ON DELETE CASCADE,
        canonical_url TEXT NOT NULL,
        host TEXT,
        title TEXT NOT NULL,
        snippet TEXT NOT NULL,
        preview_markdown_rel_path TEXT,
        word_count INTEGER NOT NULL DEFAULT 0,
        simhash_64 INTEGER NOT NULL DEFAULT 0,
        content_sha256 TEXT NOT NULL,
        relevance_score REAL NOT NULL DEFAULT 0.0,
        matched_concept_ids_json TEXT NOT NULL,
        triage_status TEXT NOT NULL,
        extraction_tier INTEGER NOT NULL,
        needs_manual_capture_reason TEXT,
        discovered_at REAL NOT NULL,
        triaged_at REAL
    );
    CREATE INDEX IF NOT EXISTS idx_crawl_candidates_notebook_status ON crawl_candidates(notebook_id, triage_status);
    CREATE INDEX IF NOT EXISTS idx_crawl_candidates_notebook_host ON crawl_candidates(notebook_id, host, triage_status);

    CREATE TABLE IF NOT EXISTS muted_domains (
        notebook_id TEXT NOT NULL REFERENCES notebooks(id) ON DELETE CASCADE,
        host TEXT NOT NULL,
        muted_at REAL NOT NULL,
        PRIMARY KEY (notebook_id, host)
    );

    CREATE TABLE IF NOT EXISTS notes (
        id TEXT PRIMARY KEY,
        notebook_id TEXT NOT NULL REFERENCES notebooks(id) ON DELETE CASCADE,
        file_rel_path TEXT NOT NULL,
        title TEXT NOT NULL,
        note_type TEXT NOT NULL,
        concept_ids_json TEXT NOT NULL,
        body_sha256 TEXT NOT NULL,
        staleness_status TEXT NOT NULL,
        is_starred INTEGER NOT NULL DEFAULT 0,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_notes_notebook ON notes(notebook_id);
    CREATE UNIQUE INDEX IF NOT EXISTS idx_notes_notebook_path ON notes(notebook_id, file_rel_path);

    CREATE TABLE IF NOT EXISTS note_anchors (
        note_id TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
        anchor_id TEXT NOT NULL,
        citation_key TEXT NOT NULL,
        PRIMARY KEY (note_id, anchor_id, citation_key)
    );
    CREATE INDEX IF NOT EXISTS idx_note_anchors_note ON note_anchors(note_id);
    CREATE INDEX IF NOT EXISTS idx_note_anchors_anchor ON note_anchors(anchor_id);

    CREATE TABLE IF NOT EXISTS concepts (
        id TEXT PRIMARY KEY,
        notebook_id TEXT NOT NULL REFERENCES notebooks(id) ON DELETE CASCADE,
        slug TEXT NOT NULL,
        canonical_name TEXT NOT NULL,
        aliases_json TEXT NOT NULL,
        summary TEXT NOT NULL,
        primary_note_id TEXT REFERENCES notes(id) ON DELETE SET NULL,
        status TEXT NOT NULL,
        cached_retrievability REAL NOT NULL DEFAULT 0.0,
        cached_median_stability REAL NOT NULL DEFAULT 0.0,
        cached_transfer_score REAL,
        cached_mastery_state TEXT NOT NULL,
        active_item_count INTEGER NOT NULL DEFAULT 0,
        due_item_count INTEGER NOT NULL DEFAULT 0,
        leech_item_count INTEGER NOT NULL DEFAULT 0,
        has_stale_anchors INTEGER NOT NULL DEFAULT 0,
        has_calibration_warning INTEGER NOT NULL DEFAULT 0,
        updated_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_concepts_notebook ON concepts(notebook_id);
    CREATE UNIQUE INDEX IF NOT EXISTS idx_concepts_notebook_slug ON concepts(notebook_id, slug);

    CREATE TABLE IF NOT EXISTS graph_edges (
        id TEXT PRIMARY KEY,
        notebook_id TEXT NOT NULL REFERENCES notebooks(id) ON DELETE CASCADE,
        from_node_type TEXT NOT NULL,
        from_node_id TEXT NOT NULL,
        to_node_type TEXT NOT NULL,
        to_node_id TEXT NOT NULL,
        edge_type TEXT NOT NULL,
        weight REAL NOT NULL DEFAULT 1.0,
        provenance TEXT NOT NULL,
        status TEXT NOT NULL,
        confidence REAL,
        evidence_anchor_id TEXT,
        rationale TEXT,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_graph_edges_notebook_status ON graph_edges(notebook_id, status);
    CREATE INDEX IF NOT EXISTS idx_graph_edges_from ON graph_edges(notebook_id, from_node_type, from_node_id, provenance);

    CREATE TABLE IF NOT EXISTS study_items (
        id TEXT PRIMARY KEY,
        notebook_id TEXT NOT NULL REFERENCES notebooks(id) ON DELETE CASCADE,
        item_type TEXT NOT NULL,
        bloom_level TEXT NOT NULL,
        enrollment_status TEXT NOT NULL,
        staleness_status TEXT NOT NULL,
        prompt_md TEXT NOT NULL,
        answer_md TEXT NOT NULL,
        choices_json TEXT,
        correct_choice_index INTEGER,
        rubric_json TEXT,
        quality_lint_score REAL NOT NULL DEFAULT 1.0,
        quality_lint_issues_json TEXT NOT NULL,
        sibling_group_id TEXT,
        fsrs_state INTEGER NOT NULL DEFAULT 0,
        fsrs_difficulty REAL NOT NULL DEFAULT 0.0,
        fsrs_stability REAL NOT NULL DEFAULT 0.0,
        fsrs_due_at REAL NOT NULL,
        fsrs_last_review_at REAL,
        fsrs_reps INTEGER NOT NULL DEFAULT 0,
        fsrs_lapses INTEGER NOT NULL DEFAULT 0,
        fsrs_elapsed_days REAL NOT NULL DEFAULT 0.0,
        fsrs_scheduled_days REAL NOT NULL DEFAULT 0.0,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_study_items_notebook_status ON study_items(notebook_id, enrollment_status, fsrs_due_at);

    CREATE TABLE IF NOT EXISTS study_item_concepts (
        study_item_id TEXT NOT NULL REFERENCES study_items(id) ON DELETE CASCADE,
        concept_id TEXT NOT NULL,
        position INTEGER NOT NULL,
        PRIMARY KEY (study_item_id, concept_id)
    );
    CREATE INDEX IF NOT EXISTS idx_study_item_concepts_concept ON study_item_concepts(concept_id);

    CREATE TABLE IF NOT EXISTS study_item_anchors (
        study_item_id TEXT NOT NULL REFERENCES study_items(id) ON DELETE CASCADE,
        anchor_id TEXT NOT NULL,
        position INTEGER NOT NULL,
        PRIMARY KEY (study_item_id, anchor_id)
    );
    CREATE INDEX IF NOT EXISTS idx_study_item_anchors_anchor ON study_item_anchors(anchor_id);

    CREATE TABLE IF NOT EXISTS review_events (
        id TEXT PRIMARY KEY,
        study_item_id TEXT NOT NULL REFERENCES study_items(id) ON DELETE CASCADE,
        notebook_id TEXT NOT NULL REFERENCES notebooks(id) ON DELETE CASCADE,
        reviewed_at REAL NOT NULL,
        device_id TEXT NOT NULL,
        review_origin TEXT NOT NULL,
        rating INTEGER NOT NULL,
        pre_confidence REAL,
        outcome_binary INTEGER NOT NULL,
        brier_error REAL,
        is_hypercorrection_event INTEGER NOT NULL DEFAULT 0,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        fsrs_stability_before REAL NOT NULL DEFAULT 0.0,
        fsrs_stability_after REAL NOT NULL DEFAULT 0.0,
        fsrs_difficulty_before REAL NOT NULL DEFAULT 0.0,
        fsrs_difficulty_after REAL NOT NULL DEFAULT 0.0,
        credit_fraction REAL NOT NULL DEFAULT 1.0
    );
    CREATE INDEX IF NOT EXISTS idx_review_events_item ON review_events(study_item_id, reviewed_at, id);
    CREATE INDEX IF NOT EXISTS idx_review_events_notebook ON review_events(notebook_id, reviewed_at, id);

    CREATE TABLE IF NOT EXISTS exam_sessions (
        id TEXT PRIMARY KEY,
        notebook_id TEXT NOT NULL REFERENCES notebooks(id) ON DELETE CASCADE,
        exam_mode TEXT NOT NULL,
        scope_concept_ids_json TEXT NOT NULL,
        status TEXT NOT NULL,
        overall_score REAL,
        session_brier_score REAL,
        high_confidence_miss_count INTEGER NOT NULL DEFAULT 0,
        created_at REAL NOT NULL,
        completed_at REAL
    );
    CREATE INDEX IF NOT EXISTS idx_exam_sessions_notebook ON exam_sessions(notebook_id);

    CREATE TABLE IF NOT EXISTS exam_attempts (
        id TEXT PRIMARY KEY,
        exam_session_id TEXT NOT NULL REFERENCES exam_sessions(id) ON DELETE CASCADE,
        study_item_id TEXT NOT NULL REFERENCES study_items(id) ON DELETE CASCADE,
        user_response_md TEXT NOT NULL,
        pre_confidence REAL NOT NULL,
        rubric_evaluation_json TEXT NOT NULL,
        score REAL NOT NULL,
        misconception_diagnosis TEXT,
        is_hypercorrection_event INTEGER NOT NULL DEFAULT 0,
        submitted_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_exam_attempts_session ON exam_attempts(exam_session_id);

    CREATE TABLE IF NOT EXISTS llm_runs (
        id TEXT PRIMARY KEY,
        notebook_id TEXT NOT NULL REFERENCES notebooks(id) ON DELETE CASCADE,
        provider_kind TEXT NOT NULL,
        model_id TEXT NOT NULL,
        status TEXT NOT NULL,
        last_seq INTEGER NOT NULL DEFAULT 0,
        usage_json TEXT,
        prompt_summary TEXT,
        error_message TEXT,
        started_at REAL NOT NULL,
        completed_at REAL
    );
    CREATE INDEX IF NOT EXISTS idx_llm_runs_notebook ON llm_runs(notebook_id, started_at);

    CREATE TABLE IF NOT EXISTS prompt_cache (
        content_sha256 TEXT NOT NULL,
        template_version TEXT NOT NULL,
        schema_version TEXT NOT NULL,
        provider_kind TEXT NOT NULL,
        model_id TEXT NOT NULL,
        result_json BLOB NOT NULL,
        created_at REAL NOT NULL,
        last_hit_at REAL NOT NULL,
        PRIMARY KEY (content_sha256, template_version, schema_version)
    );
    """
}
