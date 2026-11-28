import CoreModels
import Foundation
import StorageEngine
import Testing

@Suite("MarkdownVaultManager YAML Frontmatter, Wikilinks, Citations, Atomic Saves & Debounced FSEvents Sync")
struct MarkdownVaultManagerTests {
    private func makeTempVaultURL(prefix: String = "oln-vault-test") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Three-zone vault structure and notebook.toml atomic write/read round-trip")
    func vaultLayoutAndNotebookTOML() throws {
        let vaultURL = try makeTempVaultURL()
        defer { try? FileManager.default.removeItem(at: vaultURL) }

        let manager = MarkdownVaultManager(vaultRootURL: vaultURL)
        try manager.ensureVaultStructure()

        #expect(FileManager.default.fileExists(atPath: manager.notebooksRootURL.path))
        #expect(FileManager.default.fileExists(atPath: manager.stateRootURL.path))
        #expect(FileManager.default.fileExists(atPath: manager.backupsRootURL.path))
        #expect(FileManager.default.fileExists(atPath: manager.cacheRootURL.appendingPathComponent(".gitignore").path))

        let created = Date(timeIntervalSince1970: 1_760_200_000.123)
        let notebook = Notebook(
            slug: "swift-concurrency",
            title: "Swift \"6\" Concurrency",
            vaultRelPath: "notebooks/swift-concurrency",
            defaultTargetRetention: 0.91,
            dailyNewCardLimit: 18,
            strictGroundingMode: .pinnedOnly,
            includeUserNotesInRAG: true,
            createdAt: created,
            updatedAt: created
        )
        let saved = try manager.writeNotebookConfig(for: notebook)
        #expect(saved.relPath == "notebooks/swift-concurrency/notebook.toml")

        let parsed = try manager.readNotebookConfig(slug: "swift-concurrency")
        #expect(parsed.id == notebook.id)
        #expect(parsed.slug == notebook.slug)
        #expect(parsed.title == notebook.title)
        #expect(abs(parsed.defaultTargetRetention - 0.91) < 0.0001)
        #expect(parsed.dailyNewCardLimit == 18)
        #expect(parsed.strictGroundingMode == .pinnedOnly)
        #expect(parsed.includeUserNotesInRAG == true)
    }

    @Test("YAML frontmatter, [[wikilinks]], typed shorthand (prereq::), inline citations, and code-block exclusion")
    func yamlWikilinksTypedShorthandAndCitations() throws {
        let noteID = ULID.generate()
        let created = Date(timeIntervalSince1970: 1_760_250_000.5)
        let updated = Date(timeIntervalSince1970: 1_760_253_600.25)

        let frontmatter = NoteFrontmatter(
            id: noteID,
            title: "Actor Reentrancy: Pitfalls & Patterns",
            type: .synthesis,
            concepts: ["actor-reentrancy", "sendable", "structured-concurrency"],
            created: created,
            updated: updated,
            extraFields: ["obsidian_tag": "swift6"]
        )

        let body = """
        # Actor Reentrancy

        prereq:: [[Sendable]], [[Structured Concurrency#Task Cancellation|Cancellation]]
        contrasts_with:: [[DispatchQueue Serial Barrier]]

        Swift actors yield exclusivity across `await` suspension points [^cite_8f2a].
        Always re-validate invariants after resuming [[State Invariants|invariants]] [^cite_01JABC].

        Inline code `[[IgnoredInlineLink]]` and `[^cite_ignored]` must not be extracted.

        ```swift
        // Fenced code blocks must also be ignored
        let fake = "prereq:: [[NotAPrereq]] [[FakeLink]] [^cite_codeblock]"
        ```

        [^cite_8f2a]: Swift Concurrency Spec §Actors > Reentrancy
        [^cite_01JABC]: SE-0306 Actors Proposal
        """

        let serialized = MarkdownVaultManager.serializeNote(frontmatter: frontmatter, body: body)
        let parsed = MarkdownVaultManager.parseMarkdownNote(serialized)

        let fm = try #require(parsed.frontmatter)
        #expect(fm.id == noteID)
        #expect(fm.title == frontmatter.title)
        #expect(fm.type == .synthesis)
        #expect(fm.concepts == ["actor-reentrancy", "sendable", "structured-concurrency"])
        #expect(abs(fm.created.timeIntervalSince1970 - created.timeIntervalSince1970) < 0.01)
        #expect(abs(fm.updated.timeIntervalSince1970 - updated.timeIntervalSince1970) < 0.01)
        #expect(fm.extraFields["obsidian_tag"] == "swift6")

        // Verify wikilinks & typed shorthands (exact count, zero code-block leaks)
        #expect(parsed.wikilinks.count == 4)
        #expect(parsed.wikilinks[0] == ExtractedWikilink(target: "Sendable", edgeType: .prerequisiteOf, shorthandPrefix: "prereq"))
        #expect(parsed.wikilinks[1] == ExtractedWikilink(target: "Structured Concurrency", heading: "Task Cancellation", alias: "Cancellation", edgeType: .prerequisiteOf, shorthandPrefix: "prereq"))
        #expect(parsed.wikilinks[2] == ExtractedWikilink(target: "DispatchQueue Serial Barrier", edgeType: .contrastsWith, shorthandPrefix: "contrasts_with"))
        #expect(parsed.wikilinks[3] == ExtractedWikilink(target: "State Invariants", alias: "invariants", edgeType: .linksTo, shorthandPrefix: nil))

        // Verify inline citations + footnote definitions (zero code-block leaks)
        #expect(parsed.citations.count == 2)
        #expect(parsed.citations[0] == ExtractedCitationKey(citationKey: "cite_8f2a", rawToken: "[^cite_8f2a]", footnoteDefinition: "Swift Concurrency Spec §Actors > Reentrancy"))
        #expect(parsed.citations[1] == ExtractedCitationKey(citationKey: "cite_01JABC", rawToken: "[^cite_01JABC]", footnoteDefinition: "SE-0306 Actors Proposal"))

        // Verify inline YAML concepts array format (`concepts: [a, b]`) parses identically
        let inlineYAML = """
        ---
        id: \(noteID.canonicalString)
        title: Inline Array Test
        type: literature
        concepts: [fsrs, spaced-repetition]
        created: 2026-11-27T15:00:00Z
        updated: 2026-11-27T15:05:00Z
        ---

        Body referencing [[FSRS-6]].
        """
        let parsedInline = MarkdownVaultManager.parseMarkdownNote(inlineYAML)
        #expect(parsedInline.frontmatter?.concepts == ["fsrs", "spaced-repetition"])
        #expect(parsedInline.frontmatter?.type == .literature)
        #expect(parsedInline.wikilinks == [ExtractedWikilink(target: "FSRS-6")])
    }

    @Test("Atomic saves via FileManager.replaceItemAt leave zero temp files and update fingerprints cleanly")
    func atomicSaveReplaceItemAt() throws {
        let vaultURL = try makeTempVaultURL(prefix: "oln-atomic-test")
        defer { try? FileManager.default.removeItem(at: vaultURL) }

        let manager = MarkdownVaultManager(vaultRootURL: vaultURL)
        try manager.ensureVaultStructure()

        let noteID = ULID.generate()
        let fm1 = NoteFrontmatter(id: noteID, title: "Draft v1", type: .concept, concepts: ["wal"])
        let saved1 = try manager.saveNote(
            notebookSlug: "db",
            filename: "wal.md",
            frontmatter: fm1,
            body: "Version 1 content."
        )
        #expect(FileManager.default.fileExists(atPath: saved1.url.path))
        #expect(saved1.fingerprint.mtimeNs > 0)

        // Overwrite existing file atomically via replaceItemAt
        let fm2 = NoteFrontmatter(id: noteID, title: "Draft v2", type: .concept, concepts: ["wal", "mvcc"])
        let saved2 = try manager.saveNote(
            notebookSlug: "db",
            filename: "wal.md",
            frontmatter: fm2,
            body: "Version 2 content with [[MVCC]]."
        )
        #expect(saved2.fingerprint.sha256 != saved1.fingerprint.sha256)

        let reread = try manager.readNote(at: saved2.url)
        #expect(reread.frontmatter?.title == "Draft v2")
        #expect(reread.wikilinks == [ExtractedWikilink(target: "MVCC")])

        // Ensure zero leftover `.oln-tmp-*` files in the notes directory
        let allEntries = try FileManager.default.contentsOfDirectory(
            atPath: manager.notesDirectoryURL(slug: "db").path
        )
        #expect(allEntries == ["wal.md"])
    }

    @Test("150 ms debounced FSEvents watcher ignores self-writes and surfaces external Obsidian/VS Code edits")
    func fseventsSelfWriteSuppressionAndExternalEditSync() async throws {
        let vaultURL = try makeTempVaultURL(prefix: "oln-fsevents-test")
        defer { try? FileManager.default.removeItem(at: vaultURL) }

        let manager = MarkdownVaultManager(vaultRootURL: vaultURL, debounceMilliseconds: 150)
        try manager.ensureVaultStructure()

        let noteID = ULID.generate()
        let fm = NoteFrontmatter(id: noteID, title: "Actor Isolation", type: .concept, concepts: ["actors"])
        let initialSaved = try manager.saveNote(
            notebookSlug: "swift",
            filename: "actor-isolation.md",
            frontmatter: fm,
            body: "Initial body before watching."
        )

        let stream = try manager.watchExternalEdits()
        defer { manager.stopWatching() }

        // Give macOS FSEvents kernel registration a brief settle beat before issuing writes
        try await Task.sleep(for: .milliseconds(80))

        // Collector actor to safely gather surfaced external events across async task boundary
        actor EventBox {
            var events: [VaultFileChangeEvent] = []
            func append(_ event: VaultFileChangeEvent) { events.append(event) }
            func snapshot() -> [VaultFileChangeEvent] { events }
        }
        let box = EventBox()
        let collectorTask = Task {
            for await event in stream {
                await box.append(event)
            }
        }
        defer { collectorTask.cancel() }

        // 1. Self-write via MarkdownVaultManager MUST be suppressed (0 external events)
        let selfSaved = try manager.saveNote(
            notebookSlug: "swift",
            filename: "actor-isolation.md",
            frontmatter: fm,
            body: "Updated via app self-write."
        )
        try await Task.sleep(for: .milliseconds(320))
        #expect(await box.snapshot().isEmpty, "Self-writes must be ignored via (path, mtime_ns, sha256) tracking")

        // 2. External editor (Obsidian / VS Code) writes rapidly -> debounced 150 ms -> surfaced cleanly once!
        let externalDraft1 = MarkdownVaultManager.serializeNote(
            frontmatter: fm,
            body: "External intermediate save."
        )
        let externalDraftFinal = MarkdownVaultManager.serializeNote(
            frontmatter: fm,
            body: "External Obsidian edit adding prereq:: [[Sendable]] and citation [^cite_ext1].\n\n[^cite_ext1]: Swift Evolution"
        )

        try Data(externalDraft1.utf8).write(to: initialSaved.url, options: .atomic)
        try await Task.sleep(for: .milliseconds(40))
        try Data(externalDraftFinal.utf8).write(to: initialSaved.url, options: .atomic)

        // Wait up to 2 seconds for debounced FSEvents delivery
        var surfacedEvent: VaultFileChangeEvent?
        for _ in 0..<40 {
            let current = await box.snapshot()
            if let last = current.last {
                surfacedEvent = last
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        let event = try #require(surfacedEvent, "Expected debounced FSEvents external-edit notification")
        guard case let .modified(_, relPath, fingerprint, parsedNote) = event else {
            Issue.record("Expected .modified event for external edit, got \(event)")
            return
        }

        #expect(relPath == "notebooks/swift/notes/actor-isolation.md")
        #expect(fingerprint.sha256 != selfSaved.fingerprint.sha256)
        let note = try #require(parsedNote)
        #expect(note.frontmatter?.id == noteID)
        #expect(note.wikilinks == [ExtractedWikilink(target: "Sendable", edgeType: .prerequisiteOf, shorthandPrefix: "prereq")])
        #expect(note.citations == [ExtractedCitationKey(citationKey: "cite_ext1", rawToken: "[^cite_ext1]", footnoteDefinition: "Swift Evolution")])

        // Give any stray duplicate debounce timer time to settle and confirm coalescing worked
        try await Task.sleep(for: .milliseconds(220))
        #expect(await box.snapshot().count == 1, "Rapid external saves within 150 ms should coalesce into 1 debounced event")
    }
}
