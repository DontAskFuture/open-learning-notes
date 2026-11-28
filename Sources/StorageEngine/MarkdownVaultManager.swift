import CoreModels
import CoreServices
import CryptoKit
import Darwin
import Foundation

// MARK: - Vault Value Types

/// Exact filesystem fingerprint `(path, mtime_ns, sha256)` used for `FSEvents` self-write suppression
/// and external editor reconciliation (PRD §3.4 & FR-5.1).
public struct FileFingerprint: Codable, Sendable, Hashable {
    public let path: String
    public let mtimeNs: Int64
    public let sha256: String

    public init(path: String, mtimeNs: Int64, sha256: String) {
        self.path = path
        self.mtimeNs = mtimeNs
        self.sha256 = sha256
    }
}

/// Canonical YAML frontmatter persisted at the top of `notebooks/<slug>/notes/*.md` (PRD FR-5.1).
public struct NoteFrontmatter: Codable, Sendable, Hashable {
    public let id: ULID
    public var title: String
    public var type: NoteType
    public var concepts: [String]
    public let created: Date
    public var updated: Date
    /// Preserves unknown external frontmatter keys (e.g., Obsidian tags/aliases).
    public var extraFields: [String: String]

    public init(
        id: ULID = .generate(),
        title: String,
        type: NoteType = .concept,
        concepts: [String] = [],
        created: Date = Date(),
        updated: Date = Date(),
        extraFields: [String: String] = [:]
    ) {
        self.id = id
        self.title = title
        self.type = type
        self.concepts = concepts
        self.created = created
        self.updated = updated
        self.extraFields = extraFields
    }
}

/// Extracted `[[wikilink]]` or typed shorthand (`prereq:: [[Target]]`) from a Markdown note.
public struct ExtractedWikilink: Codable, Sendable, Hashable {
    public let target: String
    public let heading: String?
    public let alias: String?
    public let edgeType: GraphEdgeType
    public let shorthandPrefix: String?

    public init(
        target: String,
        heading: String? = nil,
        alias: String? = nil,
        edgeType: GraphEdgeType = .linksTo,
        shorthandPrefix: String? = nil
    ) {
        self.target = target
        self.heading = heading
        self.alias = alias
        self.edgeType = edgeType
        self.shorthandPrefix = shorthandPrefix
    }
}

/// Extracted inline citation key (`[^cite_<id>]`) and optional Markdown footnote definition.
public struct ExtractedCitationKey: Codable, Sendable, Hashable {
    /// Key without brackets/caret (e.g. `"cite_8f2a"` matching `NoteAnchor.citationKey`).
    public let citationKey: String
    /// Raw Markdown token (e.g. `"[^cite_8f2a]"`).
    public let rawToken: String
    public let footnoteDefinition: String?

    public init(citationKey: String, rawToken: String, footnoteDefinition: String? = nil) {
        self.citationKey = citationKey
        self.rawToken = rawToken
        self.footnoteDefinition = footnoteDefinition
    }
}

/// Parsed canonical Markdown note combining YAML frontmatter, body, links, citations, and SHA-256 digests.
public struct ParsedMarkdownNote: Sendable, Hashable {
    public let frontmatter: NoteFrontmatter?
    public let body: String
    public let wikilinks: [ExtractedWikilink]
    public let citations: [ExtractedCitationKey]
    public let bodySHA256: String
    public let fileSHA256: String

    public init(
        frontmatter: NoteFrontmatter?,
        body: String,
        wikilinks: [ExtractedWikilink],
        citations: [ExtractedCitationKey],
        bodySHA256: String,
        fileSHA256: String
    ) {
        self.frontmatter = frontmatter
        self.body = body
        self.wikilinks = wikilinks
        self.citations = citations
        self.bodySHA256 = bodySHA256
        self.fileSHA256 = fileSHA256
    }
}

/// Portable notebook configuration mirrored in `<vault>/notebooks/<slug>/notebook.toml`.
public struct NotebookConfigTOML: Codable, Sendable, Hashable {
    public let id: ULID
    public var slug: String
    public var title: String
    public var defaultTargetRetention: Double
    public var dailyNewCardLimit: Int
    public var strictGroundingMode: StrictGroundingMode
    public var includeUserNotesInRAG: Bool
    public let createdAt: Date
    public var updatedAt: Date

    public init(notebook: Notebook) {
        self.id = notebook.id
        self.slug = notebook.slug
        self.title = notebook.title
        self.defaultTargetRetention = notebook.defaultTargetRetention
        self.dailyNewCardLimit = notebook.dailyNewCardLimit
        self.strictGroundingMode = notebook.strictGroundingMode
        self.includeUserNotesInRAG = notebook.includeUserNotesInRAG
        self.createdAt = notebook.createdAt
        self.updatedAt = notebook.updatedAt
    }

    public init(
        id: ULID,
        slug: String,
        title: String,
        defaultTargetRetention: Double = 0.90,
        dailyNewCardLimit: Int = 15,
        strictGroundingMode: StrictGroundingMode = .allSources,
        includeUserNotesInRAG: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.slug = slug
        self.title = title
        self.defaultTargetRetention = defaultTargetRetention
        self.dailyNewCardLimit = dailyNewCardLimit
        self.strictGroundingMode = strictGroundingMode
        self.includeUserNotesInRAG = includeUserNotesInRAG
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Metadata returned after an atomic vault save.
public struct SavedVaultFile: Sendable, Hashable {
    public let url: URL
    public let relPath: String
    public let fingerprint: FileFingerprint

    public init(url: URL, relPath: String, fingerprint: FileFingerprint) {
        self.url = url
        self.relPath = relPath
        self.fingerprint = fingerprint
    }
}

/// External filesystem change surfaced by the 150 ms debounced `FSEvents` watcher.
public enum VaultFileChangeEvent: Sendable, Hashable {
    case created(url: URL, relPath: String, fingerprint: FileFingerprint, parsedNote: ParsedMarkdownNote?)
    case modified(url: URL, relPath: String, fingerprint: FileFingerprint, parsedNote: ParsedMarkdownNote?)
    case deleted(url: URL, relPath: String)
}

// MARK: - MarkdownVaultManager

/// Manages the canonical plain-Markdown vault layout (`<vault>/notebooks/<slug>/{notebook.toml, notes/*.md, sources/*.md}`):
/// - YAML frontmatter serialization & parsing (`id`, `title`, `type`, `concepts`, `created`, `updated`)
/// - `[[wikilinks]]`, typed shorthand (`prereq:: [[Target]]`), and inline citation (`[^cite_<id>]`) extraction
/// - Atomic writes using `FileManager.replaceItemAt`
/// - 150 ms debounced macOS `FSEvents` directory watcher tracking `(path, mtime_ns, sha256)` to ignore
///   self-writes while cleanly surfacing external Obsidian / VS Code edits (PRD §§3.4, 5.1).
public final class MarkdownVaultManager: @unchecked Sendable {
    public let vaultRootURL: URL
    public let notebooksRootURL: URL
    public let stateRootURL: URL
    public let backupsRootURL: URL
    public let cacheRootURL: URL
    public let debounceMilliseconds: Int

    private let canonicalVaultPath: String
    private let canonicalNotebooksPath: String

    private let stateLock = NSLock()
    private var knownFingerprints: [String: FileFingerprint] = [:]
    private var pendingSelfWriteSHA256: [String: String] = [:]
    private var watcherBridge: FSEventsWatcherBridge?
    private var continuations: [UUID: AsyncStream<VaultFileChangeEvent>.Continuation] = [:]

    public init(vaultRootURL: URL, debounceMilliseconds: Int = 150) {
        let resolvedRoot = vaultRootURL.resolvingSymlinksInPath().standardizedFileURL
        self.vaultRootURL = resolvedRoot
        self.notebooksRootURL = resolvedRoot.appendingPathComponent("notebooks", isDirectory: true)
        self.stateRootURL = resolvedRoot.appendingPathComponent("state", isDirectory: true)
        self.backupsRootURL = self.stateRootURL.appendingPathComponent("backups", isDirectory: true)
        self.cacheRootURL = resolvedRoot.appendingPathComponent(".cache", isDirectory: true)
        self.debounceMilliseconds = max(10, debounceMilliseconds)
        self.canonicalVaultPath = resolvedRoot.path
        self.canonicalNotebooksPath = self.notebooksRootURL.path
    }

    deinit {
        stopWatching()
    }

    // MARK: - Vault Directory Management

    /// Creates the three-zone vault layout (`notebooks/`, `state/backups/`, `.cache/temp/`, `.cache/.gitignore`).
    public func ensureVaultStructure() throws {
        let fm = FileManager.default
        let dirs = [
            notebooksRootURL,
            stateRootURL,
            backupsRootURL,
            cacheRootURL,
            cacheRootURL.appendingPathComponent("temp", isDirectory: true)
        ]
        for dir in dirs {
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                throw StorageError.vaultIOError(
                    path: dir.path,
                    message: "Failed to create vault directory: \(error.localizedDescription)"
                )
            }
        }

        let gitignoreURL = cacheRootURL.appendingPathComponent(".gitignore")
        if !fm.fileExists(atPath: gitignoreURL.path) {
            _ = try atomicWrite(data: Data("*\n!.gitignore\n".utf8), to: gitignoreURL)
        }
    }

    public func notebookDirectoryURL(slug: String) -> URL {
        notebooksRootURL.appendingPathComponent(slug, isDirectory: true)
    }

    public func notesDirectoryURL(slug: String) -> URL {
        notebookDirectoryURL(slug: slug).appendingPathComponent("notes", isDirectory: true)
    }

    public func sourcesDirectoryURL(slug: String) -> URL {
        notebookDirectoryURL(slug: slug).appendingPathComponent("sources", isDirectory: true)
    }

    public func notebookTOMLURL(slug: String) -> URL {
        notebookDirectoryURL(slug: slug).appendingPathComponent("notebook.toml", isDirectory: false)
    }

    /// Creates `notebooks/<slug>/{notes, sources}` on disk.
    public func ensureNotebookDirectories(slug: String) throws {
        let fm = FileManager.default
        for dir in [notebookDirectoryURL(slug: slug), notesDirectoryURL(slug: slug), sourcesDirectoryURL(slug: slug)] {
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                throw StorageError.vaultIOError(
                    path: dir.path,
                    message: "Failed to create notebook directory: \(error.localizedDescription)"
                )
            }
        }
    }

    // MARK: - `notebook.toml` Serialization & Parsing

    @discardableResult
    public func writeNotebookConfig(_ config: NotebookConfigTOML) throws -> SavedVaultFile {
        try ensureNotebookDirectories(slug: config.slug)
        let toml = Self.serializeNotebookTOML(config)
        let url = notebookTOMLURL(slug: config.slug)
        let fingerprint = try atomicWrite(data: Data(toml.utf8), to: url)
        return SavedVaultFile(url: url, relPath: relativePath(for: url), fingerprint: fingerprint)
    }

    @discardableResult
    public func writeNotebookConfig(for notebook: Notebook) throws -> SavedVaultFile {
        try writeNotebookConfig(NotebookConfigTOML(notebook: notebook))
    }

    public func readNotebookConfig(slug: String) throws -> NotebookConfigTOML {
        let url = notebookTOMLURL(slug: slug)
        let raw: String
        do {
            raw = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw StorageError.vaultIOError(
                path: url.path,
                message: "Failed to read notebook.toml: \(error.localizedDescription)"
            )
        }
        return try Self.parseNotebookTOML(raw, path: url.path)
    }

    // MARK: - Note & Source Snapshot Atomic Read / Write

    @discardableResult
    public func saveNote(
        notebookSlug: String,
        filename: String,
        frontmatter: NoteFrontmatter,
        body: String
    ) throws -> SavedVaultFile {
        try ensureNotebookDirectories(slug: notebookSlug)
        let safeFilename = filename.hasSuffix(".md") ? filename : "\(filename).md"
        let destination = notesDirectoryURL(slug: notebookSlug).appendingPathComponent(safeFilename)
        let rendered = Self.serializeNote(frontmatter: frontmatter, body: body)
        let fingerprint = try atomicWrite(data: Data(rendered.utf8), to: destination)
        return SavedVaultFile(url: destination, relPath: relativePath(for: destination), fingerprint: fingerprint)
    }

    public func readNote(at url: URL) throws -> ParsedMarkdownNote {
        let content: String
        do {
            content = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw StorageError.vaultIOError(
                path: url.path,
                message: "Failed to read Markdown note: \(error.localizedDescription)"
            )
        }
        return Self.parseMarkdownNote(content)
    }

    @discardableResult
    public func saveSourceSnapshot(
        notebookSlug: String,
        filename: String,
        markdown: String
    ) throws -> SavedVaultFile {
        try ensureNotebookDirectories(slug: notebookSlug)
        let safeFilename = filename.hasSuffix(".md") ? filename : "\(filename).md"
        let destination = sourcesDirectoryURL(slug: notebookSlug).appendingPathComponent(safeFilename)
        let fingerprint = try atomicWrite(data: Data(markdown.utf8), to: destination)
        return SavedVaultFile(url: destination, relPath: relativePath(for: destination), fingerprint: fingerprint)
    }

    public func listNoteFiles(notebookSlug: String) throws -> [URL] {
        let dir = notesDirectoryURL(slug: notebookSlug)
        guard FileManager.default.fileExists(atPath: dir.path) else { return [] }
        do {
            let items = try FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
            return items
                .filter { $0.pathExtension.lowercased() == "md" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        } catch {
            throw StorageError.vaultIOError(
                path: dir.path,
                message: "Failed to list notes directory: \(error.localizedDescription)"
            )
        }
    }

    /// Atomically writes `data` to `destinationURL` using a same-directory temp file and
    /// `FileManager.replaceItemAt`, recording `(path, mtime_ns, sha256)` so the `FSEvents` watcher
    /// ignores our own self-write cleanly.
    public func atomicWrite(data: Data, to destinationURL: URL) throws -> FileFingerprint {
        let fm = FileManager.default
        let resolvedDest = destinationURL.resolvingSymlinksInPath().standardizedFileURL
        let parentDir = resolvedDest.deletingLastPathComponent()

        do {
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        } catch {
            throw StorageError.vaultIOError(
                path: parentDir.path,
                message: "Failed to create parent directory: \(error.localizedDescription)"
            )
        }

        let canonicalPath = Self.canonicalPath(for: resolvedDest)
        let sha256 = Self.sha256Hex(data)

        // Pre-register self-write SHA-256 before mutating disk so even instant FSEvents callbacks suppress it.
        stateLock.lock()
        pendingSelfWriteSHA256[canonicalPath] = sha256
        stateLock.unlock()

        let tempURL = parentDir.appendingPathComponent(".\(resolvedDest.lastPathComponent).oln-tmp-\(UUID().uuidString)")
        do {
            try data.write(to: tempURL, options: [])
            if fm.fileExists(atPath: resolvedDest.path) {
                _ = try fm.replaceItemAt(
                    resolvedDest,
                    withItemAt: tempURL,
                    backupItemName: nil,
                    options: [.usingNewMetadataOnly]
                )
            } else {
                do {
                    try fm.moveItem(at: tempURL, to: resolvedDest)
                } catch {
                    // Handle concurrent creation race with atomic replaceItemAt
                    if fm.fileExists(atPath: resolvedDest.path) {
                        _ = try fm.replaceItemAt(
                            resolvedDest,
                            withItemAt: tempURL,
                            backupItemName: nil,
                            options: [.usingNewMetadataOnly]
                        )
                    } else {
                        throw error
                    }
                }
            }
        } catch {
            try? fm.removeItem(at: tempURL)
            stateLock.lock()
            pendingSelfWriteSHA256.removeValue(forKey: canonicalPath)
            stateLock.unlock()
            throw StorageError.vaultIOError(
                path: resolvedDest.path,
                message: "Atomic write failed: \(error.localizedDescription)"
            )
        }

        let mtimeNs = Self.readMtimeNs(path: canonicalPath) ?? 0
        let fingerprint = FileFingerprint(path: canonicalPath, mtimeNs: mtimeNs, sha256: sha256)

        stateLock.lock()
        knownFingerprints[canonicalPath] = fingerprint
        pendingSelfWriteSHA256.removeValue(forKey: canonicalPath)
        stateLock.unlock()

        return fingerprint
    }

    // MARK: - 150 ms Debounced `FSEvents` Directory Watcher

    /// Starts watching `<vault>/notebooks/` via macOS `FSEvents` with `debounceMilliseconds` (default 150 ms)
    /// and returns an `AsyncStream` emitting only genuine external edits (ignoring self-writes).
    public func watchExternalEdits() throws -> AsyncStream<VaultFileChangeEvent> {
        try ensureVaultStructure()
        try startWatchingIfNeeded()

        let token = UUID()
        return AsyncStream<VaultFileChangeEvent> { continuation in
            stateLock.lock()
            continuations[token] = continuation
            stateLock.unlock()

            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.stateLock.lock()
                self.continuations.removeValue(forKey: token)
                self.stateLock.unlock()
            }
        }
    }

    /// Starts the underlying `FSEvents` stream if not already running and snapshots initial file fingerprints.
    public func startWatchingIfNeeded() throws {
        try ensureVaultStructure()
        stateLock.lock()
        if watcherBridge != nil {
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        // Snapshot all existing watched files so only subsequent external edits fire events
        let initialSnapshot = scanWatchedFingerprints()
        stateLock.lock()
        for (path, fp) in initialSnapshot {
            if knownFingerprints[path] == nil {
                knownFingerprints[path] = fp
            }
        }

        let bridge = FSEventsWatcherBridge(
            watchRootPath: canonicalNotebooksPath,
            debounceMilliseconds: debounceMilliseconds
        ) { [weak self] changedPath in
            self?.reconcileDebouncedPath(changedPath)
        }
        try bridge.start()
        watcherBridge = bridge
        stateLock.unlock()
    }

    /// Stops and invalidates the `FSEvents` stream cleanly and finishes active event streams.
    public func stopWatching() {
        stateLock.lock()
        let bridge = watcherBridge
        watcherBridge = nil
        let activeContinuations = Array(continuations.values)
        continuations.removeAll()
        stateLock.unlock()

        bridge?.stop()
        for continuation in activeContinuations {
            continuation.finish()
        }
    }

    /// Returns the currently tracked fingerprint for a file URL, if known.
    public func trackedFingerprint(for url: URL) -> FileFingerprint? {
        let canonical = Self.canonicalPath(for: url)
        stateLock.lock()
        defer { stateLock.unlock() }
        return knownFingerprints[canonical]
    }

    // MARK: - YAML Frontmatter, `[[wikilinks]]`, Typed Shorthand & Citation Parsing

    public static func serializeNote(frontmatter: NoteFrontmatter, body: String) -> String {
        var lines: [String] = ["---"]
        lines.append("id: \(frontmatter.id.canonicalString)")
        lines.append("title: \(yamlQuoted(frontmatter.title))")
        lines.append("type: \(frontmatter.type.rawValue)")
        if frontmatter.concepts.isEmpty {
            lines.append("concepts: []")
        } else {
            lines.append("concepts:")
            for concept in frontmatter.concepts {
                lines.append("  - \(yamlScalar(concept))")
            }
        }
        lines.append("created: \(formatISO8601(frontmatter.created))")
        lines.append("updated: \(formatISO8601(frontmatter.updated))")

        for key in frontmatter.extraFields.keys.sorted() {
            if let value = frontmatter.extraFields[key] {
                lines.append("\(key): \(yamlScalar(value))")
            }
        }
        lines.append("---")

        let normalizedBody = body.hasPrefix("\n") ? String(body.dropFirst()) : body
        if normalizedBody.isEmpty {
            return lines.joined(separator: "\n") + "\n"
        }
        let trailingNewline = normalizedBody.hasSuffix("\n") ? "" : "\n"
        return lines.joined(separator: "\n") + "\n\n" + normalizedBody + trailingNewline
    }

    public static func parseMarkdownNote(_ rawMarkdown: String) -> ParsedMarkdownNote {
        let fileSHA256 = sha256Hex(Data(rawMarkdown.utf8))
        let normalized = rawMarkdown.replacingOccurrences(of: "\r\n", with: "\n")
        let (frontmatter, body) = splitAndParseFrontmatter(normalized)
        let bodySHA256 = sha256Hex(Data(body.utf8))
        let wikilinks = extractWikilinks(from: body)
        let citations = extractCitationKeys(from: body)

        return ParsedMarkdownNote(
            frontmatter: frontmatter,
            body: body,
            wikilinks: wikilinks,
            citations: citations,
            bodySHA256: bodySHA256,
            fileSHA256: fileSHA256
        )
    }

    /// Extracts both typed shorthand links (`prereq:: [[Target]]`) and standard `[[wikilinks]]`,
    /// cleanly ignoring fenced code blocks and inline code spans.
    public static func extractWikilinks(from markdownBody: String) -> [ExtractedWikilink] {
        let lines = markdownBody.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var inFence = false
        var fenceChar: Character = "`"
        var results: [ExtractedWikilink] = []

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let ch = trimmed.first ?? "`"
                if !inFence {
                    inFence = true
                    fenceChar = ch
                } else if ch == fenceChar {
                    inFence = false
                }
                continue
            }
            if inFence { continue }

            let sanitized = maskInlineCodeSpans(in: line)
            results.append(contentsOf: extractWikilinksFromLine(sanitized))
        }
        return results
    }

    /// Extracts inline citation keys (`[^cite_<id>]`) and attaches any matching footnote definitions
    /// (`[^cite_<id>]: ...`), ignoring fenced code blocks and inline code spans.
    public static func extractCitationKeys(from markdownBody: String) -> [ExtractedCitationKey] {
        let lines = markdownBody.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var inFence = false
        var fenceChar: Character = "`"

        var definitions: [String: String] = [:]
        var inlineOrder: [String] = []
        var seenInline: Set<String> = []

        let defRegex = try? NSRegularExpression(pattern: #"^\s*\[\^(cite_[A-Za-z0-9_-]+)\]:\s*(.*)$"#)
        let inlineRegex = try? NSRegularExpression(pattern: #"\[\^(cite_[A-Za-z0-9_-]+)\]"#)

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let ch = trimmed.first ?? "`"
                if !inFence {
                    inFence = true
                    fenceChar = ch
                } else if ch == fenceChar {
                    inFence = false
                }
                continue
            }
            if inFence { continue }

            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            if let defRegex, let match = defRegex.firstMatch(in: line, range: fullRange) {
                let key = nsLine.substring(with: match.range(at: 1))
                let defText = nsLine.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
                definitions[key] = defText
                continue
            }

            let sanitized = maskInlineCodeSpans(in: line)
            let nsSanitized = sanitized as NSString
            let sanitizedRange = NSRange(location: 0, length: nsSanitized.length)
            if let inlineRegex {
                for match in inlineRegex.matches(in: sanitized, range: sanitizedRange) {
                    let key = nsSanitized.substring(with: match.range(at: 1))
                    if seenInline.insert(key).inserted {
                        inlineOrder.append(key)
                    }
                }
            }
        }

        return inlineOrder.map { key in
            ExtractedCitationKey(
                citationKey: key,
                rawToken: "[^\(key)]",
                footnoteDefinition: definitions[key]
            )
        }
    }

    // MARK: - Private Watcher Reconciliation

    private func reconcileDebouncedPath(_ rawPath: String) {
        let resolvedURL = URL(fileURLWithPath: rawPath).resolvingSymlinksInPath().standardizedFileURL
        let canonicalPath = resolvedURL.path

        guard Self.isWatchedVaultFile(path: canonicalPath) else { return }

        let fm = FileManager.default
        if !fm.fileExists(atPath: canonicalPath) {
            stateLock.lock()
            let wasKnown = knownFingerprints.removeValue(forKey: canonicalPath) != nil
            let activeContinuations = Array(continuations.values)
            stateLock.unlock()

            if wasKnown {
                let relPath = relativePath(for: resolvedURL)
                for continuation in activeContinuations {
                    continuation.yield(.deleted(url: resolvedURL, relPath: relPath))
                }
            }
            return
        }

        guard let currentMtimeNs = Self.readMtimeNs(path: canonicalPath) else { return }

        stateLock.lock()
        let existing = knownFingerprints[canonicalPath]
        let pendingSHA = pendingSelfWriteSHA256[canonicalPath]
        stateLock.unlock()

        // Fast-path: identical mtime_ns -> file did not change
        if let existing, existing.mtimeNs == currentMtimeNs {
            return
        }

        guard let fileData = try? Data(contentsOf: resolvedURL) else { return }
        let currentSHA = Self.sha256Hex(fileData)

        // Ignore self-writes (either in-flight or already recorded with identical SHA-256)
        if pendingSHA == currentSHA {
            return
        }
        if let existing, existing.sha256 == currentSHA {
            let updated = FileFingerprint(path: canonicalPath, mtimeNs: currentMtimeNs, sha256: currentSHA)
            stateLock.lock()
            knownFingerprints[canonicalPath] = updated
            stateLock.unlock()
            return
        }

        let newFingerprint = FileFingerprint(path: canonicalPath, mtimeNs: currentMtimeNs, sha256: currentSHA)
        let parsedNote: ParsedMarkdownNote?
        if resolvedURL.pathExtension.lowercased() == "md",
           let text = String(data: fileData, encoding: .utf8) {
            parsedNote = Self.parseMarkdownNote(text)
        } else {
            parsedNote = nil
        }

        stateLock.lock()
        let isNew = (knownFingerprints[canonicalPath] == nil)
        knownFingerprints[canonicalPath] = newFingerprint
        let activeContinuations = Array(continuations.values)
        stateLock.unlock()

        let relPath = relativePath(for: resolvedURL)
        let event: VaultFileChangeEvent = isNew
            ? .created(url: resolvedURL, relPath: relPath, fingerprint: newFingerprint, parsedNote: parsedNote)
            : .modified(url: resolvedURL, relPath: relPath, fingerprint: newFingerprint, parsedNote: parsedNote)

        for continuation in activeContinuations {
            continuation.yield(event)
        }
    }

    private func scanWatchedFingerprints() -> [String: FileFingerprint] {
        var result: [String: FileFingerprint] = [:]
        guard let enumerator = FileManager.default.enumerator(
            at: notebooksRootURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return result
        }

        for case let fileURL as URL in enumerator {
            let resolved = fileURL.resolvingSymlinksInPath().standardizedFileURL
            let path = resolved.path
            guard Self.isWatchedVaultFile(path: path) else { continue }
            guard let mtimeNs = Self.readMtimeNs(path: path),
                  let data = try? Data(contentsOf: resolved) else { continue }
            result[path] = FileFingerprint(path: path, mtimeNs: mtimeNs, sha256: Self.sha256Hex(data))
        }
        return result
    }

    private func relativePath(for url: URL) -> String {
        let path = Self.canonicalPath(for: url)
        let prefix = canonicalVaultPath.hasSuffix("/") ? canonicalVaultPath : canonicalVaultPath + "/"
        if path.hasPrefix(prefix) {
            return String(path.dropFirst(prefix.count))
        }
        return url.lastPathComponent
    }

    private static func isWatchedVaultFile(path: String) -> Bool {
        let filename = URL(fileURLWithPath: path).lastPathComponent
        if filename.hasPrefix(".") || filename.contains(".oln-tmp-") {
            return false
        }
        let lower = filename.lowercased()
        return lower.hasSuffix(".md") || lower == "notebook.toml"
    }

    private static func canonicalPath(for url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func readMtimeNs(path: String) -> Int64? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return Int64(st.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(st.st_mtimespec.tv_nsec)
    }

    public static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Private YAML / TOML / Regex Parsing Helpers

    private static func splitAndParseFrontmatter(_ text: String) -> (NoteFrontmatter?, String) {
        guard text.hasPrefix("---\n") || text == "---" else {
            return (nil, text)
        }
        let afterOpening = text.index(text.startIndex, offsetBy: min(4, text.count))
        let remainder = text[afterOpening...]
        let lines = remainder.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        var closingIndex: Int?
        for (idx, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "..." {
                closingIndex = idx
                break
            }
        }
        guard let closingIndex else {
            return (nil, text)
        }

        let yamlLines = Array(lines[0..<closingIndex])
        let bodyStart = closingIndex + 1
        var bodyLines = bodyStart < lines.count ? Array(lines[bodyStart...]) : []
        while bodyLines.first?.isEmpty == true {
            bodyLines.removeFirst()
        }
        let body = bodyLines.joined(separator: "\n")

        let frontmatter = parseYAMLFrontmatter(lines: yamlLines)
        return (frontmatter, body)
    }

    private static func parseYAMLFrontmatter(lines: [String]) -> NoteFrontmatter? {
        var scalars: [String: String] = [:]
        var listFields: [String: [String]] = [:]
        var activeListKey: String?

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                continue
            }
            if let key = activeListKey, trimmed.hasPrefix("- ") {
                let item = unquoteYAML(String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces))
                listFields[key, default: []].append(item)
                continue
            }
            activeListKey = nil

            guard let colonIdx = rawLine.firstIndex(of: ":") else { continue }
            let key = rawLine[..<colonIdx].trimmingCharacters(in: .whitespaces).lowercased()
            let rawValue = rawLine[rawLine.index(after: colonIdx)...].trimmingCharacters(in: .whitespaces)

            if rawValue.isEmpty {
                activeListKey = key
                listFields[key] = listFields[key] ?? []
            } else if rawValue.hasPrefix("[") && rawValue.hasSuffix("]") {
                let inner = rawValue.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
                if inner.isEmpty {
                    listFields[key] = []
                } else {
                    listFields[key] = inner
                        .split(separator: ",")
                        .map { unquoteYAML(String($0).trimmingCharacters(in: .whitespaces)) }
                        .filter { !$0.isEmpty }
                }
            } else {
                scalars[key] = unquoteYAML(rawValue)
            }
        }

        guard let rawID = scalars["id"], let id = ULID(rawID) else {
            return nil
        }

        let title = scalars["title"] ?? ""
        let noteType = scalars["type"].flatMap(NoteType.init(rawValue:)) ?? .concept
        let concepts = listFields["concepts"] ?? []
        let created = scalars["created"].flatMap(parseISO8601) ?? Date()
        let updated = scalars["updated"].flatMap(parseISO8601) ?? created

        let reservedKeys: Set<String> = ["id", "title", "type", "concepts", "created", "updated"]
        var extras: [String: String] = [:]
        for (k, v) in scalars where !reservedKeys.contains(k) {
            extras[k] = v
        }

        return NoteFrontmatter(
            id: id,
            title: title,
            type: noteType,
            concepts: concepts,
            created: created,
            updated: updated,
            extraFields: extras
        )
    }

    private static func extractWikilinksFromLine(_ line: String) -> [ExtractedWikilink] {
        var links: [ExtractedWikilink] = []
        var consumedRanges: [NSRange] = []

        let nsLine = line as NSString
        let fullRange = NSRange(location: 0, length: nsLine.length)

        // 1. Typed shorthand syntax: e.g. `prereq:: [[Sendable]]` or `contrasts_with:: [[A]], [[B]]`
        let typedPattern = #"(?i)\b(prereq|prerequisite|prerequisite_of|part_of|part|implements|contrasts_with|contrasts|contradicts|encompasses|cited_in|links_to)::\s*(\[\[[^\]]+\]\](?:\s*,\s*\[\[[^\]]+\]\])*)"#
        let singleLinkPattern = #"\[\[([^\]]+)\]\]"#

        if let typedRegex = try? NSRegularExpression(pattern: typedPattern),
           let linkRegex = try? NSRegularExpression(pattern: singleLinkPattern) {
            for match in typedRegex.matches(in: line, range: fullRange) {
                let prefix = nsLine.substring(with: match.range(at: 1)).lowercased()
                let edgeType = mapShorthandToEdgeType(prefix)
                let targetsRange = match.range(at: 2)
                let targetsSlice = nsLine.substring(with: targetsRange)
                let nsTargets = targetsSlice as NSString

                for linkMatch in linkRegex.matches(in: targetsSlice, range: NSRange(location: 0, length: nsTargets.length)) {
                    let inner = nsTargets.substring(with: linkMatch.range(at: 1))
                    if let parsed = parseWikilinkInner(inner, edgeType: edgeType, shorthandPrefix: prefix) {
                        links.append(parsed)
                    }
                    let absoluteRange = NSRange(
                        location: targetsRange.location + linkMatch.range.location,
                        length: linkMatch.range.length
                    )
                    consumedRanges.append(absoluteRange)
                }
            }

            // 2. Standard `[[Target]]`, `[[Target|Alias]]`, `[[Target#Heading|Alias]]` outside typed spans
            for match in linkRegex.matches(in: line, range: fullRange) {
                let range = match.range
                let isConsumed = consumedRanges.contains { consumed in
                    NSIntersectionRange(consumed, range).length > 0
                }
                if isConsumed { continue }
                let inner = nsLine.substring(with: match.range(at: 1))
                if let parsed = parseWikilinkInner(inner, edgeType: .linksTo, shorthandPrefix: nil) {
                    links.append(parsed)
                }
            }
        }
        return links
    }

    private static func parseWikilinkInner(
        _ inner: String,
        edgeType: GraphEdgeType,
        shorthandPrefix: String?
    ) -> ExtractedWikilink? {
        let trimmed = inner.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let targetPart: String
        let alias: String?
        if let pipeIdx = trimmed.firstIndex(of: "|") {
            targetPart = String(trimmed[..<pipeIdx]).trimmingCharacters(in: .whitespaces)
            let aliasRaw = String(trimmed[trimmed.index(after: pipeIdx)...]).trimmingCharacters(in: .whitespaces)
            alias = aliasRaw.isEmpty ? nil : aliasRaw
        } else {
            targetPart = trimmed
            alias = nil
        }

        let target: String
        let heading: String?
        if let hashIdx = targetPart.firstIndex(of: "#") {
            target = String(targetPart[..<hashIdx]).trimmingCharacters(in: .whitespaces)
            let headingRaw = String(targetPart[targetPart.index(after: hashIdx)...]).trimmingCharacters(in: .whitespaces)
            heading = headingRaw.isEmpty ? nil : headingRaw
        } else {
            target = targetPart
            heading = nil
        }

        guard !target.isEmpty else { return nil }
        return ExtractedWikilink(
            target: target,
            heading: heading,
            alias: alias,
            edgeType: edgeType,
            shorthandPrefix: shorthandPrefix
        )
    }

    private static func mapShorthandToEdgeType(_ prefix: String) -> GraphEdgeType {
        switch prefix.lowercased() {
        case "prereq", "prerequisite", "prerequisite_of":
            return .prerequisiteOf
        case "part", "part_of":
            return .partOf
        case "implements":
            return .implements
        case "contrasts", "contrasts_with":
            return .contrastsWith
        case "contradicts":
            return .contradicts
        case "encompasses":
            return .encompasses
        case "cited_in":
            return .citedIn
        default:
            return .linksTo
        }
    }

    /// Replaces inline backtick code spans with spaces of equal length so code examples do not
    /// trigger false `[[wikilink]]` or `[^cite_...]` matches.
    private static func maskInlineCodeSpans(in line: String) -> String {
        guard line.contains("`") else { return line }
        var out = ""
        out.reserveCapacity(line.count)
        var inCode = false
        for ch in line {
            if ch == "`" {
                inCode.toggle()
                out.append(" ")
            } else if inCode {
                out.append(" ")
            } else {
                out.append(ch)
            }
        }
        return out
    }

    private static func serializeNotebookTOML(_ config: NotebookConfigTOML) -> String {
        """
        id = \(tomlQuoted(config.id.canonicalString))
        slug = \(tomlQuoted(config.slug))
        title = \(tomlQuoted(config.title))
        default_target_retention = \(config.defaultTargetRetention)
        daily_new_card_limit = \(config.dailyNewCardLimit)
        strict_grounding_mode = \(tomlQuoted(config.strictGroundingMode.rawValue))
        include_user_notes_in_rag = \(config.includeUserNotesInRAG ? "true" : "false")
        created_at = \(tomlQuoted(formatISO8601(config.createdAt)))
        updated_at = \(tomlQuoted(formatISO8601(config.updatedAt)))
        """
    }

    private static func parseNotebookTOML(_ raw: String, path: String) throws -> NotebookConfigTOML {
        var map: [String: String] = [:]
        for line in raw.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix("[") {
                continue
            }
            guard let eqIdx = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[..<eqIdx].trimmingCharacters(in: .whitespaces)
            let value = trimmed[trimmed.index(after: eqIdx)...].trimmingCharacters(in: .whitespaces)
            map[key] = unquoteYAML(value)
        }

        guard let idStr = map["id"], let id = ULID(idStr),
              let slug = map["slug"],
              let title = map["title"] else {
            throw StorageError.corruptedData(message: "Invalid notebook.toml at \(path): missing id/slug/title")
        }

        return NotebookConfigTOML(
            id: id,
            slug: slug,
            title: title,
            defaultTargetRetention: map["default_target_retention"].flatMap(Double.init) ?? 0.90,
            dailyNewCardLimit: map["daily_new_card_limit"].flatMap(Int.init) ?? 15,
            strictGroundingMode: map["strict_grounding_mode"].flatMap(StrictGroundingMode.init(rawValue:)) ?? .allSources,
            includeUserNotesInRAG: map["include_user_notes_in_rag"] == "true",
            createdAt: map["created_at"].flatMap(parseISO8601) ?? Date(),
            updatedAt: map["updated_at"].flatMap(parseISO8601) ?? Date()
        )
    }

    private static func yamlQuoted(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
    }

    private static func tomlQuoted(_ value: String) -> String {
        yamlQuoted(value)
    }

    private static func yamlScalar(_ value: String) -> String {
        let needsQuotes = value.isEmpty
            || value.contains(":")
            || value.contains("#")
            || value.contains("\"")
            || value.contains("'")
            || value.contains("\n")
            || value.hasPrefix(" ")
            || value.hasSuffix(" ")
        return needsQuotes ? yamlQuoted(value) : value
    }

    private static func unquoteYAML(_ raw: String) -> String {
        guard raw.count >= 2 else { return raw }
        if raw.hasPrefix("\"") && raw.hasSuffix("\"") {
            let inner = String(raw.dropFirst().dropLast())
            return inner
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
        }
        if raw.hasPrefix("'") && raw.hasSuffix("'") {
            return String(raw.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        return raw
    }

    private static func formatISO8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private static func parseISO8601(_ raw: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = fractional.date(from: raw) {
            return parsed
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: raw)
    }
}

// MARK: - Private macOS `FSEvents` Bridge (150 ms Debounced)

private final class FSEventsWatcherBridge: @unchecked Sendable {
    private let watchRootPath: String
    private let debounceMilliseconds: Int
    private let onDebouncedPath: @Sendable (String) -> Void
    private let queue = DispatchQueue(label: "open-learning-notes.storage.fsevents", qos: .utility)

    private let lock = NSLock()
    private var streamRef: FSEventStreamRef?
    private var pendingWorkItems: [String: DispatchWorkItem] = [:]
    private var isStopped = false

    init(
        watchRootPath: String,
        debounceMilliseconds: Int,
        onDebouncedPath: @escaping @Sendable (String) -> Void
    ) {
        self.watchRootPath = watchRootPath
        self.debounceMilliseconds = debounceMilliseconds
        self.onDebouncedPath = onDebouncedPath
    }

    deinit {
        stop()
    }

    func start() throws {
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, clientInfo, numEvents, eventPaths, _, _ in
            guard let clientInfo else { return }
            let bridge = Unmanaged<FSEventsWatcherBridge>.fromOpaque(clientInfo).takeUnretainedValue()
            let cfPaths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
            var paths: [String] = []
            paths.reserveCapacity(numEvents)
            for idx in 0..<numEvents {
                if let rawPtr = CFArrayGetValueAtIndex(cfPaths, idx) {
                    let cfStr = Unmanaged<CFString>.fromOpaque(rawPtr).takeUnretainedValue()
                    paths.append(cfStr as String)
                }
            }
            bridge.scheduleDebounced(paths: paths)
        }

        let pathsToWatch = [watchRootPath as CFString] as CFArray
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
        )

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            pathsToWatch,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.05,
            flags
        ) else {
            throw StorageError.vaultIOError(
                path: watchRootPath,
                message: "Unable to create macOS FSEvents stream"
            )
        }

        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            throw StorageError.vaultIOError(
                path: watchRootPath,
                message: "Unable to start macOS FSEvents stream"
            )
        }
        lock.lock()
        streamRef = stream
        lock.unlock()
    }

    func stop() {
        lock.lock()
        if isStopped {
            lock.unlock()
            return
        }
        isStopped = true
        let itemsToCancel = Array(pendingWorkItems.values)
        pendingWorkItems.removeAll()
        let stream = streamRef
        streamRef = nil
        lock.unlock()

        for workItem in itemsToCancel {
            workItem.cancel()
        }
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    private func scheduleDebounced(paths: [String]) {
        for rawPath in paths {
            let path = URL(fileURLWithPath: rawPath).resolvingSymlinksInPath().standardizedFileURL.path
            let workItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lock.lock()
                if self.isStopped {
                    self.lock.unlock()
                    return
                }
                self.pendingWorkItems.removeValue(forKey: path)
                self.lock.unlock()
                self.onDebouncedPath(path)
            }

            lock.lock()
            if isStopped {
                lock.unlock()
                return
            }
            let previous = pendingWorkItems.updateValue(workItem, forKey: path)
            lock.unlock()

            previous?.cancel()
            queue.asyncAfter(
                deadline: .now() + .milliseconds(debounceMilliseconds),
                execute: workItem
            )
        }
    }
}
