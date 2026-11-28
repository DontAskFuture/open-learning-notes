import CoreModels
import Foundation
import LLMBackends

extension OpenLearningCoreEngine {
    // MARK: - Projects CRUD & Notebook Assignment

    public func listProjects(includeArchived: Bool = false) async throws -> [Project] {
        try await knowledgeStore.listProjects(includeArchived: includeArchived)
    }

    public func listProjectDTOs(includeArchived: Bool = false) async throws -> [ProjectDTO] {
        let projects = try await knowledgeStore.listProjects(includeArchived: includeArchived)
        var dtos: [ProjectDTO] = []
        dtos.reserveCapacity(projects.count)
        for project in projects {
            let notebooks = try await knowledgeStore.listNotebooks(projectID: project.id)
            dtos.append(ProjectDTO(project: project, notebookCount: notebooks.count))
        }
        return dtos
    }

    public func fetchProject(id: ULID) async throws -> Project? {
        try await knowledgeStore.fetchProject(id: id)
    }

    @discardableResult
    public func createProject(
        name: String,
        summary: String = "",
        iconName: String = "folder",
        accentColorHex: String = "#3B82F6"
    ) async throws -> Project {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw DomainError.invalidInput(field: "name", reason: "Project name cannot be empty")
        }

        let existing = try await knowledgeStore.listProjects(includeArchived: true)
        let existingSlugs = Set(existing.map(\.slug))
        let baseSlug = Self.slugify(trimmedName)
        var uniqueSlug = baseSlug
        var suffix = 2
        while existingSlugs.contains(uniqueSlug) {
            uniqueSlug = "\(baseSlug)-\(suffix)"
            suffix += 1
        }

        let nextSortOrder = (existing.map(\.sortOrder).max() ?? -1) + 1
        let now = Date()
        let resolvedIcon = iconName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "folder"
            : iconName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedColor = accentColorHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "#3B82F6"
            : accentColorHex.trimmingCharacters(in: .whitespacesAndNewlines)

        let project = Project(
            id: .generate(at: now),
            slug: uniqueSlug,
            name: trimmedName,
            summary: summary.trimmingCharacters(in: .whitespacesAndNewlines),
            iconName: resolvedIcon,
            accentColorHex: resolvedColor,
            isArchived: false,
            sortOrder: nextSortOrder,
            createdAt: now,
            updatedAt: now
        )
        try await knowledgeStore.createProject(project)
        return project
    }

    @discardableResult
    public func createProject(_ request: CreateProjectRequestDTO) async throws -> ProjectDTO {
        let project = try await createProject(
            name: request.name,
            summary: request.summary,
            iconName: request.iconName,
            accentColorHex: request.accentColorHex
        )
        return ProjectDTO(project: project, notebookCount: 0)
    }

    @discardableResult
    public func updateProject(_ project: Project) async throws -> Project {
        let trimmedName = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw DomainError.invalidInput(field: "name", reason: "Project name cannot be empty")
        }

        var updated = project
        updated.name = trimmedName
        updated.summary = project.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.updatedAt = Date()
        try await knowledgeStore.updateProject(updated)
        return updated
    }

    /// Deletes a project and cleanly detaches any notebooks/conversations assigned to it
    /// (`projectID = nil`), preserving all user notebooks, notes, study items, and conversations.
    public func deleteProject(id: ULID) async throws {
        try await knowledgeStore.deleteProject(id: id)
    }

    /// Reassigns `notebookID` to `toProjectID` (or detaches it from projects when `nil`),
    /// and keeps its persisted conversations aligned with the notebook's project.
    @discardableResult
    public func moveNotebook(notebookID: ULID, toProjectID: ULID?) async throws -> Notebook {
        var notebook = try await requireNotebook(id: notebookID)
        if let toProjectID {
            _ = try await requireProject(id: toProjectID)
        }

        let now = Date()
        notebook.projectID = toProjectID
        notebook.updatedAt = now
        try await knowledgeStore.updateNotebook(notebook)
        _ = try vaultManager.writeNotebookConfig(for: notebook)

        let conversations = try await knowledgeStore.listConversations(notebookID: notebookID)
        for var conversation in conversations where conversation.projectID != toProjectID {
            conversation.projectID = toProjectID
            try await knowledgeStore.updateConversation(conversation)
        }

        return notebook
    }

    // MARK: - Persistent Conversations CRUD

    /// Lists conversations for `notebookID` ordered pinned-first, then newest `updatedAt`.
    public func listConversations(notebookID: ULID) async throws -> [Conversation] {
        try await knowledgeStore.listConversations(notebookID: notebookID)
    }

    /// Lists conversations across all notebooks in `projectID` ordered pinned-first, then newest `updatedAt`.
    public func listConversations(projectID: ULID) async throws -> [Conversation] {
        try await knowledgeStore.listConversations(projectID: projectID)
    }

    public func fetchConversation(id: ULID) async throws -> Conversation? {
        try await knowledgeStore.fetchConversation(id: id)
    }

    @discardableResult
    public func createConversation(
        notebookID: ULID,
        title: String = "New Conversation",
        groundingMode: StrictGroundingMode? = nil,
        selectedSourceIDs: [ULID]? = nil
    ) async throws -> Conversation {
        let notebook = try await requireNotebook(id: notebookID)
        let resolvedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "New Conversation"
            : title.trimmingCharacters(in: .whitespacesAndNewlines)

        let resolvedMode = groundingMode ?? notebook.strictGroundingMode
        let resolvedSourceIDs: [ULID]
        if let selectedSourceIDs {
            resolvedSourceIDs = selectedSourceIDs
        } else {
            let sources = try await knowledgeStore.listSources(notebookID: notebookID)
            resolvedSourceIDs = sources
                .filter { $0.isSelectedForQA && $0.status != .archived }
                .map(\.id)
        }

        let now = Date()
        let conversation = Conversation(
            id: .generate(at: now),
            notebookID: notebook.id,
            projectID: notebook.projectID,
            title: resolvedTitle,
            providerKind: providerSelection.providerKind,
            modelID: providerSelection.modelID,
            groundingMode: resolvedMode,
            selectedSourceIDs: resolvedSourceIDs,
            providerSessionID: nil,
            isPinned: false,
            messageCount: 0,
            lastMessagePreview: "",
            createdAt: now,
            updatedAt: now
        )
        try await knowledgeStore.createConversation(conversation)
        return conversation
    }

    /// Loads ordered messages for `conversationID` and hydrates citation metadata cache
    /// so saved `[C#]` pills resolve cleanly after app restarts.
    public func loadConversationMessages(conversationID: ULID) async throws -> [ConversationMessage] {
        let conversation = try await requireConversation(id: conversationID)
        let messages = try await knowledgeStore.listConversationMessages(conversationID: conversationID)
        for message in messages {
            for chip in message.retrievedChips {
                cacheCitationChip(chip, notebookID: conversation.notebookID)
            }
            for chip in message.verifiedCitations {
                cacheCitationChip(chip, notebookID: conversation.notebookID)
            }
        }
        return messages
    }

    @discardableResult
    public func renameConversation(conversationID: ULID, title: String) async throws -> Conversation {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DomainError.invalidInput(field: "title", reason: "Conversation title cannot be empty")
        }
        var conversation = try await requireConversation(id: conversationID)
        conversation.title = trimmed
        conversation.updatedAt = Date()
        try await knowledgeStore.updateConversation(conversation)
        return conversation
    }

    @discardableResult
    public func setConversationPinned(conversationID: ULID, isPinned: Bool) async throws -> Conversation {
        var conversation = try await requireConversation(id: conversationID)
        conversation.isPinned = isPinned
        conversation.updatedAt = Date()
        try await knowledgeStore.updateConversation(conversation)
        return conversation
    }

    /// Updates a persisted conversation's active provider/model and clears any pinned CLI session ID
    /// when switching models or providers so the next turn never reuses an incompatible session.
    @discardableResult
    public func updateConversationModel(
        conversationID: ULID,
        providerKind: ProviderKind,
        modelID: String?
    ) async throws -> Conversation {
        var conversation = try await requireConversation(id: conversationID)
        let normalizedModel = modelID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanModel = (normalizedModel?.isEmpty == false) ? normalizedModel : nil
        if conversation.providerKind != providerKind || conversation.modelID != cleanModel {
            conversation.providerSessionID = nil
        }
        conversation.providerKind = providerKind
        conversation.modelID = cleanModel
        try await knowledgeStore.updateConversation(conversation)
        return conversation
    }

    public func deleteConversation(conversationID: ULID) async throws {
        try await knowledgeStore.deleteConversation(id: conversationID)
    }

    // MARK: - Internal Conversation Persistence Helpers

    func cacheCitationChip(_ chip: CitationChip, notebookID: ULID) {
        if chunkMetadataCache[chip.chunkID] == nil {
            chunkMetadataCache[chip.chunkID] = CachedChunkMetadata(
                chunkID: chip.chunkID,
                sourceID: chip.sourceID,
                snapshotID: chip.snapshotID,
                notebookID: notebookID,
                sourceTitle: chip.sourceTitle,
                headingPath: chip.headingPath,
                trustTier: chip.trustTier,
                charStart: chip.charStart,
                charEnd: chip.charEnd,
                pageNumber: chip.pageNumber,
                text: chip.verbatimExcerpt
            )
        }
    }

    func recordConversationUserTurn(
        conversationID: ULID,
        prompt: String,
        groundingMode: StrictGroundingMode,
        providerKind: ProviderKind,
        modelID: String?,
        selectedSourceIDs: [ULID]?
    ) async throws -> (conversation: Conversation, userTimestamp: Date) {
        var conversation = try await requireConversation(id: conversationID)
        let userTimestamp = max(Date(), conversation.updatedAt.addingTimeInterval(0.001))

        let userMessage = ConversationMessage(
            id: .generate(at: userTimestamp),
            conversationID: conversationID,
            role: .user,
            contentMarkdown: prompt,
            groundingMode: groundingMode,
            providerLabel: "You",
            railLatencyMs: nil,
            totalLatencyMs: nil,
            retrievedChips: [],
            verifiedCitations: [],
            warningMessage: nil,
            createdAt: userTimestamp
        )
        try await knowledgeStore.appendConversationMessage(userMessage)

        let trimmedTitle = conversation.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedTitle.isEmpty || trimmedTitle.caseInsensitiveCompare("New Conversation") == .orderedSame {
            conversation.title = Self.autoTitle(fromPrompt: prompt)
        }

        if let refreshed = try await knowledgeStore.fetchConversation(id: conversationID) {
            conversation.messageCount = refreshed.messageCount
            conversation.lastMessagePreview = refreshed.lastMessagePreview
        } else {
            conversation.messageCount += 1
            conversation.lastMessagePreview = Self.conversationPreview(from: prompt)
        }

        let normalizedModel = modelID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanModel = (normalizedModel?.isEmpty == false) ? normalizedModel : nil
        let providerChanged = conversation.providerKind != providerKind
        let modelChanged = cleanModel != nil && conversation.modelID != nil && conversation.modelID != cleanModel
        if providerChanged || modelChanged {
            conversation.providerSessionID = nil
        }

        conversation.groundingMode = groundingMode
        conversation.providerKind = providerKind
        if providerChanged {
            conversation.modelID = cleanModel
        } else if let cleanModel {
            conversation.modelID = cleanModel
        }
        if let selectedSourceIDs {
            conversation.selectedSourceIDs = selectedSourceIDs
        }
        conversation.updatedAt = userTimestamp
        try await knowledgeStore.updateConversation(conversation)

        return (conversation, userTimestamp)
    }

    func recordConversationAssistantTurn(
        conversationID: ULID,
        contentMarkdown: String,
        groundingMode: StrictGroundingMode,
        providerKind: ProviderKind,
        modelID: String?,
        providerLabel: String,
        railLatencyMs: Int?,
        totalLatencyMs: Int?,
        retrievedChips: [CitationChip],
        verifiedCitations: [CitationChip],
        warningMessage: String?,
        providerSessionID: String?,
        userTimestamp: Date
    ) async {
        let assistantTimestamp = max(Date(), userTimestamp.addingTimeInterval(0.001))
        let assistantMessage = ConversationMessage(
            id: .generate(at: assistantTimestamp),
            conversationID: conversationID,
            role: .assistant,
            contentMarkdown: contentMarkdown,
            groundingMode: groundingMode,
            providerLabel: providerLabel,
            railLatencyMs: railLatencyMs,
            totalLatencyMs: totalLatencyMs,
            retrievedChips: retrievedChips,
            verifiedCitations: verifiedCitations,
            warningMessage: warningMessage,
            createdAt: assistantTimestamp
        )

        do {
            try await knowledgeStore.appendConversationMessage(assistantMessage)
            if var conversation = try await knowledgeStore.fetchConversation(id: conversationID) {
                conversation.groundingMode = groundingMode
                conversation.providerKind = providerKind
                if let modelID, !modelID.isEmpty {
                    conversation.modelID = modelID
                }
                if let providerSessionID, !providerSessionID.isEmpty {
                    conversation.providerSessionID = providerSessionID
                }
                conversation.lastMessagePreview = Self.conversationPreview(from: contentMarkdown)
                conversation.updatedAt = assistantTimestamp
                try await knowledgeStore.updateConversation(conversation)
            }
        } catch {
            // Non-fatal: streaming run already produced events; preserve best-effort telemetry.
        }
    }

    static func autoTitle(fromPrompt prompt: String, maxLength: Int = 56) -> String {
        let collapsed = prompt
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        guard !collapsed.isEmpty else {
            return "New Conversation"
        }
        guard collapsed.count > maxLength else {
            return collapsed
        }

        let cutoffIndex = collapsed.index(collapsed.startIndex, offsetBy: maxLength)
        let prefix = String(collapsed[..<cutoffIndex])
        if let lastSpace = prefix.lastIndex(of: " "),
           prefix.distance(from: prefix.startIndex, to: lastSpace) >= maxLength / 2 {
            let trimmed = String(prefix[..<lastSpace]).trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed + "…"
        }
        return prefix.trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    static func conversationPreview(from markdown: String, maxLength: Int = 140) -> String {
        let singleLine = markdown
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard singleLine.count > maxLength else {
            return singleLine
        }
        let endIndex = singleLine.index(singleLine.startIndex, offsetBy: maxLength)
        return String(singleLine[..<endIndex]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    static func providerDisplayLabel(
        providerKind: ProviderKind,
        modelID: String?,
        directAPIProvider: DirectAPIProvider? = nil,
        isOfflineFallback: Bool = false
    ) -> String {
        if isOfflineFallback {
            return "Local Grounded Fallback"
        }
        let baseName: String
        switch providerKind {
        case .claudeCode:
            baseName = "Claude Code"
        case .antigravity:
            baseName = "Antigravity"
        case .directAPI:
            switch directAPIProvider {
            case .anthropic: baseName = "Anthropic"
            case .openAI: baseName = "OpenAI"
            case .gemini: baseName = "Gemini"
            case nil: baseName = "Direct API"
            }
        case .codex:
            baseName = "Codex"
        case .acpGeneric:
            baseName = "ACP"
        case .localMLX:
            baseName = "Local MLX"
        }
        if let modelID, !modelID.isEmpty, modelID != "default" {
            return "\(baseName) · \(modelID)"
        }
        return baseName
    }
}
