# `open-learning-notes`

A **local-first, ultra-fast native macOS NotebookLM alternative** engineered in **Swift 6** for deep concept mastery — combining verifiable closed-world source grounding with your existing Bring-Your-Own (BYO) coding CLI subscriptions (`claude`, `agy`) and BYOK Direct APIs, **Ping Documentation** living watchers, guarded auto-crawl triage, native **FSRS-6** spaced repetition, and a **Prerequisite Mastery DAG** knowledge graph.

> **Documentation:**
> - [Product Requirements Document (`docs/PRD.md`)](docs/PRD.md) — Verified v1.0 specification, data model, 33 functional requirements (`FR-*`), threat model, and performance/memory SLOs.
> - [Sprint 0 Empirical Validation Report (`docs/sprint-0-spikes.md`)](docs/sprint-0-spikes.md) — Live macOS 15 toolchain checks and runtime security lockdown findings for `agy acp` (`S0-1`) and `claude` (`S0-4`).

---

## Architecture

### 6 Modular Swift 6 Packages (+ Native macOS 15 App Shell)

`open-learning-notes` builds with **zero external SPM dependencies** on Apple Silicon macOS 15+ using native system frameworks (`libsqlite3` with WAL + `FTS5`, `Accelerate`/`vDSP`, `PDFKit`, `Vision`, `JavaScriptCore`, `CoreML`/`NaturalLanguage`, `SwiftUI`, and AppKit `TextKit 2`), enabling deterministic, offline-safe Command Line Tools builds in seconds:

| Module | Dependencies | Responsibility |
| :--- | :--- | :--- |
| **`CoreModels`** | `Foundation` only | Monotonic Crockford Base32 `ULID`, domain entities, `SourceSectionsChanged` events, `LLMProviderAdapter` contract, OpenAI-strict JSON Schema definitions & validator, service protocols, and `/api/v1` + `/ws/v1` DTOs. Zero UI or SQLite dependencies. |
| **`StorageEngine`** | `CoreModels`, `libsqlite3` (WAL + `FTS5`), `Accelerate` (`vDSP`) | Two-DB storage split (`state/knowledge.sqlite` + append-only JSONL backups vs. disposable `.cache/search-index.sqlite`), hybrid `FTS5` BM25 + ARM64 `vDSP` SIMD vector RRF search, local embeddings, and canonical Markdown vault sync (`FSEvents`). |
| **`LLMBackends`** | `CoreModels` | Hardened `CLIProcessRunner` (`setpgid` orphan-free teardown, empty `0555` cwd, login-shell `PATH`), Mode A zero-tool `ClaudeCodeAdapter`, `AntigravityAdapter` (`agy acp --stdio --sandbox` with host auto-deny), co-equal `DirectAPIAdapter`, warm worker pool, and Dual-Lane Concurrency Governor. |
| **`IngestionEngine`** | `CoreModels`, `PDFKit`, `Vision`, `JavaScriptCore` | Deterministic extraction waterfall (Tier 0 `llms.txt`/`.md`, Tier 1 `sitemap.xml`/RSS/GitHub `/docs`, Tier 2 HTML readability → Markdown, Tier 4 `PDFKit` + Vision OCR), conditional HTTP `ETag`/per-heading SHA-256 Ping watcher, and bounded `robots.txt`/SimHash crawl engine. |
| **`StudyGraphEngine`** | `CoreModels`, `Accelerate` | Pure Swift 6 **FSRS-6** DSR scheduler (21 weights, soft reset `min(S, 3 d)`, multi-device `<4 h` same-session dedupe replay), W3C `TextQuoteSelector` 3-tier fuzzy re-anchoring, Matuschak card quality linter, interleaved review queue, mastery rollups, and Sugiyama Prerequisite DAG + 2-Hop Ego layout & bottleneck BFS. |
| **`CoreEngine`** | All 5 libraries above | Headless orchestration facade (`OpenLearningCoreEngine`) with **zero `SwiftUI`/`AppKit` imports** (`FR-6.1`): `<30 ms` local Grounding Rail, closed-world `[C#]` citation verification, Pin + Ping staleness propagation, Triage promotion, and remote API seams. |
| **`OpenLearningNotesApp`** | `CoreEngine` + macOS UI | Native macOS 15 SwiftUI + AppKit desktop shell (`TextKit 2`, `PDFView`, SwiftUI `Canvas` graph, `MenuBarExtra` `.accessory` deep-idle lifecycle). |

### Two-Database Storage Split & Plain-Markdown Ownership

To preserve **zero lock-in** and **zero accidental study/citation loss**, each user vault is strictly partitioned into three zones:

```text
~/Documents/OpenLearningVault/
├── notebooks/<slug>/
│   ├── notebook.toml              # Portable notebook config & watch policies
│   ├── notes/*.md                 # CANONICAL user Markdown notes (YAML id:, [[wikilinks]])
│   └── sources/                   # CANONICAL immutable source Markdown snapshots & raw PDFs
├── state/                         # CANONICAL DURABLE STORE (never wiped on re-index)
│   ├── knowledge.sqlite           # Notebooks, Sources, SourceAnchors, Concepts, GraphEdges,
│   │                              # StudyItems, append-only ULID ReviewEvents, CrawlCandidates
│   └── backups/                   # Append-only JSONL backups of review & card history
└── .cache/                        # TRULY DISPOSABLE & GITIGNORED DERIVED INDEX
    ├── search-index.sqlite        # SourceChunks, FTS5 BM25, SIMD vectors, centroid caches
    └── temp/                      # Ephemeral crawl previews & PDF thumbnails
```

Deleting `.cache/search-index.sqlite` and rebuilding the index preserves **100%** of notes, FSRS-6 review history, W3C source anchors, and curated graph edges.

### Mode A BYO CLI Security Lockdown & ToS Stewardship

Crawled web pages, GitHub documentation, and PDFs are treated as **untrusted inputs**. All v0.1 BYO coding CLI execution runs strictly under **Mode A (`closedWorldNoTools`)**:

- **Isolated Empty `0555` Working Directory:** Every CLI subprocess runs with `currentDirectoryURL` pinned to an app-managed empty read-only directory outside both the vault and `$HOME`, inside its own process group (`setpgid`) for zero-orphan `SIGINT → SIGTERM → SIGKILL` teardown.
- **Runtime Tool Enforcement (Not Prompt-Only):**
  - **`claude` (`ClaudeCodeAdapter`):** Invoked with `--safe-mode --tools "" --strict-mcp-config --disable-slash-commands` (never `--bare`, preserving user Keychain/OAuth subscriptions while verifying `tools: []`).
  - **`agy` (`AntigravityAdapter`):** Invoked exclusively over **`agy acp --stdio --sandbox --disable-telemetry --include-default-customizations=false`** with the Swift ACP host programmatically auto-denying 100% of `session/request_permission` requests and cancelling on any unexpected tool call. (`agy -p` is banned for untrusted sources per [Sprint 0 `S0-1`](docs/sprint-0-spikes.md).)
  - **`DirectAPIAdapter` (BYOK):** Zero `tools` declared in Anthropic / OpenAI / Gemini HTTPS payloads; API keys stored in macOS Keychain.
- **No OAuth Scraping & No Unattended CLI Polling:** The app never reads or replays vendor OAuth tokens and never triggers consumer coding CLIs from background timers. Local `ETag`/SHA-256 doc pings, crawl relevance scoring, search, and FSRS-6 reviews run **100% locally with zero LLM calls**.

### Four-State Apple Silicon Memory Budget

Engineered for a **16 GB MacBook Air** floor:

- **State 1 — Deep Idle (`.accessory` menu bar):** `<= 80 MB` RAM (`<0.2%` CPU) — tears down windows, reaps warm CLI workers, unloads embedders, and shrinks SQLite caches on last window close.
- **State 2 — Active Reading, Notes & Search:** `<= 450 MB` RAM.
- **State 3 — Active Grounded Q&A (Warm CLI Worker):** `<= 1.0 GB` RAM (1 warm worker on `<= 16 GB` Macs, recycled at 20 turns / 10 min idle / 400 MB RSS).
- **State 4 — Peak Transient (V1.5 SPA Crawl / Optional Local MLX):** `<= 1.5 GB` standard / `<= 2.8 GB` local MLX.

---

## Prerequisites

- **Hardware & OS:** Apple Silicon Mac (`arm64`) running **macOS 15.0+ (Sequoia)**
- **Toolchain:** **Swift 6.1+** via Apple Command Line Tools (`xcode-select --install`) — full Xcode IDE is **not** required
- **Optional LLM Backends** *(all local search, note editing, PDF reading, FSRS-6 reviews, and knowledge graph views work 100% offline with zero LLM configured)*:
  - [`claude`](https://docs.anthropic.com/en/docs/claude-code) CLI signed in via `claude auth login` (Claude Pro/Max/Ultra)
  - `agy` (Antigravity) CLI signed in (`agy models` returns active models)
  - Direct BYOK API key (Anthropic, OpenAI, or Google Gemini) configured in Settings

---

## Quick Start

```bash
# 1. Build all 6 Swift 6 libraries and the macOS app executable
swift build

# 2. Run the full Swift Testing suite (zero XCTest dependency)
swift test

# Strict zero-warning verification
swift test -Xswiftc -warnings-as-errors

# 3. Launch the native macOS app directly from SwiftPM
swift run OpenLearningNotesApp

# 4. Build, sign, and verify a standalone macOS .app bundle
./scripts/bundle-app.sh
open build/OpenLearningNotes.app
```

### Packaging & App Icon Options

```bash
# Fast debug bundle using an isolated scratch directory
./scripts/bundle-app.sh --configuration debug --scratch-path /tmp/oln-build

# Direct Developer ID signing with Hardened Runtime (--options runtime + --timestamp)
./scripts/bundle-app.sh --sign-identity "Developer ID Application: Your Name (TEAMID)"

# Regenerate only the macOS squircle AppIcon.icns directly
swift scripts/generate-app-icon.swift --output build/AppIcon.icns
```

The bundled app (`build/OpenLearningNotes.app`) uses bundle identifier `dev.openlearningnotes.app`, targets macOS `15.0+`, declares explicit TCC usage strings (`NSDocumentsFolderUsageDescription`, `NSDesktopFolderUsageDescription`, `NSLocalNetworkUsageDescription`) per [PRD §3.6](docs/PRD.md#36-packaging-distribution--background-helper), includes zero dangerous entitlements, and is verified with `codesign --verify --deep --strict`.

---

## Phased Roadmap

| Phase | Scope | Key Capabilities |
| :--- | :--- | :--- |
| **v0.1 — Mac Core MVP** | Native macOS 15+ Apple Silicon App | 6-module Swift 6 architecture & Two-DB Markdown vault; Mode A Grounded Q&A (`<30 ms` local Grounding Rail, deterministic `[C#]` citations, `claude` / `agy acp` / BYOK Direct API); **Pin + Ping Documentation** (`llms.txt`, GitHub `/docs`, Tier 0–2 + `PDFKit`/Vision OCR, conditional `ETag` + section SHA-256 + W3C fuzzy re-anchoring + side-by-side stale diff + soft FSRS reset); bounded Auto-Crawl → quarantined **Reading Triage Inbox**; citation-grounded flashcards (**Card Staging Queue** + Matuschak linter + **FSRS-6** interleaved review + Mastery Summary); native Markdown notes + SwiftUI `Canvas` **Prerequisite DAG** & **2-Hop Ego View**; headless `CoreEngine` `/api/v1` + ULID `ReviewEvent` seams. |
| **V1.5 — Phone Remote & Deep Mastery** | Offline-First Mobile PWA + Deeper Study | Embedded **Hummingbird 2** (`127.0.0.1`) over **Tailscale Serve** / Cloudflare Named Tunnel with zero-log `#fragment` QR pairing, `seq`-resumable WebSockets, **Offline-First Mobile PWA** (IndexedDB due cards + ULID outbox + multi-device `<4 h` dedupe guard), and **1-Tap Apple Shortcut**; **Adaptive Micro-Exams** & 3-min Pre-Tests (batched 1-turn rubric grading + Brier/hypercorrection calibration); `CodexAdapter`, `ACPGenericAdapter`, `LocalMLXAdapter`, and optional MLX `nomic-embed`; opt-in **Mode B** read-only local repo Deep Research; ephemeral max-2 `WKWebView` SPA crawler; Ghost AI Graph Suggestions & Weak-Prerequisite Bottleneck Finder; `NSBackgroundActivityScheduler` digests. |
| **V2 — Native Ecosystem & Scale** | Native iOS + 10k-Node Metal Graph | **Thin Native iOS Companion App** (Share Extension, Bonjour LAN + pinned TLS, native GRDB) + optional **Zero-Knowledge E2EE Cloud Relay**; **Metal `MTKView` + GPU Barnes-Hut** global vault graph (`10k+` nodes at `60–120 FPS`); **Feynman Teach-Back Evaluator**, **Faded Worked Examples Ladder** (Expertise Reversal gating), **FIRe `encompasses`** repetition compression, and on-device FSRS-6 weight optimizer; `SMAppService.agent` LaunchAgent extraction; cross-notebook `same_as` concept registry & Anki `.apkg` / Obsidian bridges. |
