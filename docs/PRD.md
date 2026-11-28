# Product Requirements Document (PRD): `open-learning-notes`

**Document Status:** v1.0 Implementation-Ready PRD (Verified & Locked Scope)  
**Product Name:** `open-learning-notes`  
**Platform Baseline:** Native macOS 15+ (Sequoia) on Apple Silicon (`arm64`), with progressive `@available(macOS 26, *)` enhancements; Offline-First Mobile PWA in V1.5; Thin Native iOS Companion App in V2  
**Distribution:** Direct Developer ID Signed, Notarized, Hardened Runtime (Non-Sandboxed) `.dmg`/`.zip` + Homebrew Cask + Sparkle 2 Auto-Updates *(Explicitly Non-Mac App Store)*  
**Primary Beachhead Persona:** Technical Builders & Software Engineers  
**Date:** 2026-11-27

---

## 1. Executive Summary, Product Positioning, Target Persona & Non-Goals

### 1.1 Executive Summary
`open-learning-notes` is a **local-first, ultra-fast native macOS NotebookLM alternative engineered for deep concept mastery**. It combines the verifiable closed-world source grounding and instant inline citations that make NotebookLM trustworthy with four capabilities cloud notebooks cannot deliver:
1. **BYO Coding-Subscription Reasoning:** Runs reasoning, synthesis, and structured study generation over the user's existing local coding CLIs (`claude`, `agy`, and V1.1/V1.5 `codex`) plus a co-equal BYOK Direct API adapter—eliminating redundant SaaS AI fees while strictly isolating untrusted documents from shell/filesystem tools.
2. **Native Sub-50 ms Local Speed & Plain-File Ownership:** Built in Swift 6, SwiftUI, AppKit TextKit 2, SQLite WAL (`GRDB` + `FTS5` + `sqlite-vec`), and bundled Apple Silicon CoreML embeddings. All search, reading, citation jumps, note editing, FSRS-6 review drills, and knowledge graph navigation execute 100% locally in milliseconds, while user notes and source snapshots remain portable plain-text Markdown on disk.
3. **Living Documentation ("Ping Documentation") & Guarded Auto-Crawl:** Unifies **Pin** (anchoring authoritative docs like `llms.txt`, GitHub `/docs`, RFCs, and specs) and **Ping/Watch** (zero-LLM conditional HTTP `ETag`/per-heading SHA-256 diffing with W3C fuzzy re-anchoring that flags only impacted notes and flashcards as stale), paired with bounded, centroid-filtered auto-crawling quarantined in a human-gated Reading Triage Inbox.
4. **Evidence-Based Study Loop & Prerequisite Mastery Graph:** Moves learners beyond passive AI chat into durable retention via citation-grounded atomic flashcards (human-gated Card Staging Queue + `swift-fsrs` FSRS-6 interleaved reviews), structured adaptive micro-exams (V1.5), and a mastery-heatmap Prerequisite DAG knowledge graph—extending to an **offline-first Phone Remote Control PWA** over Tailscale Serve / Cloudflare Named Tunnel in V1.5.

### 1.2 Competitive Positioning & Differentiation Wedge

| Dimension | NotebookLM (Cloud Bar) | Obsidian (+ Plugins) | RemNote | Logseq | AnythingLLM | **`open-learning-notes`** |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **Runtime & Feel** | Cloud web app; network-bound | Electron + Markdown folder; slows under heavy plugins | Cloud-first Electron/web outliner | Electron outliner transitioning to SQLite DB | Electron / Docker RAG workbench | **Native Swift 6 / AppKit TextKit 2 / Canvas -> Metal (`<50 ms` local ops)** |
| **Source Grounding & Citations** | Gold standard closed-world RAG + clickable inline highlights | Weak/fragile community RAG plugins | Good PDF highlight->card links; weak cross-doc RAG | Block refs; no native RAG verifier | Good chunk citations; weak reader/note loop | **Parity+:** Closed-world `[C#]` grounding + W3C `SourceAnchor` surviving doc updates |
| **Living Docs & Auto-Crawl** | Static snapshots; cloud Deep Research | Manual web clipper plugins | Manual upload | Manual capture | Basic URL/repo scrape; no staleness propagation | **Unified Pin+Ping watcher + guarded auto-crawl -> Triage Inbox** |
| **Evidence-Based Study** | Ephemeral quizzes/cards; no longitudinal SRS | Brittle third-party SRS plugins | Class-leading inline SRS; cloud lock-in | Basic `#card` syntax | None | **Native `swift-fsrs` FSRS-6 + Card Staging + Micro-Exams (V1.5) + Mastery DAG** |
| **Knowledge Graph** | None | Best-in-class visual graph (hairball risk) | Document hierarchy focus | Block backlinks; messy macro graph | None | **Disciplined 4-node typed Prerequisite DAG + 2-Hop Ego + Mastery Heatmap** |
| **LLM Cost & Backend** | Separate Google compute tier | API keys / fragile plugins | Proprietary AI credits | External scripts | API keys / Ollama | **BYO Coding CLIs (`claude`, `agy`, V1.5 `codex`/ACP) + BYOK Direct API + V1.5 Local MLX** |

### 1.3 Target Personas
- **Primary Beachhead Persona (v0.1): Technical Builders & Software Engineers**
  - *Profile:* Staff/senior/mid-level engineers, systems programmers, and AI builders continuously mastering fast-moving specifications (Swift Concurrency, Rust async, Kubernetes, SQLite internals, RFCs, framework docs, `llms.txt` sites, GitHub `/docs` trees).
  - *Environment:* Apple Silicon Mac (macOS 15+), already subscribing to Claude Pro/Max/Ultra, Antigravity / Google AI Pro/Ultra, or ChatGPT Plus/Pro (Codex); values keyboard-first native speed, Git-compatible Markdown files, privacy, and zero cloud lock-in.
  - *Core Pain:* Cloud NotebookLM freezes docs at upload time, cannot reuse coding subscriptions, lacks spaced repetition or concept graphs, and locks notes in the cloud; Obsidian+Anki+ChatGPT creates a slow, fragmented "Franken-stack" with broken citations.
- **Secondary Persona (Supported Cleanly Without Dictating v0.1 Trade-offs): Technical Researchers & Graduate Students**
  - *Profile:* Learners synthesizing academic PDFs, arXiv papers, and textbooks alongside specs. Served via native `PDFKit` + Apple Vision on-device OCR (`VNRecognizeTextRequest` on macOS 15, upgrading to structured `RecognizeDocumentsRequest` on macOS 26+) and page-anchored citations.

### 1.4 Explicit Non-Goals
`open-learning-notes` will **explicitly NOT** attempt the following:
1. **Mac App Store / Sandboxed Distribution:** App Sandbox blocks executing user-installed Homebrew/npm/`~/.local/bin` CLIs and reading CLI auth configs (`~/.claude`, `~/.codex`). Direct notarized Developer ID distribution is permanent.
2. **Electron or Web-Wrapper Desktop Shell:** Native macOS Swift/AppKit responsiveness (`<8 ms` keystroke, `<= 80 MB` deep idle) is a non-negotiable product moat.
3. **OAuth Token Harvesting or Subscription Proxying:** The app will never read, extract, copy, or replay vendor OAuth tokens or cookies, nor pool subscriptions across users.
4. **Unattended 24/7 Coding-CLI Polling Daemons:** Background schedules never invoke consumer coding CLIs automatically (protecting shared 5-hour coding quotas and respecting vendor anti-abuse ToS).
5. **General Open-Web Chatbot:** Competing with ChatGPT/Claude web for open-ended general chat dilutes the closed-world citation trust invariant.
6. **Unbounded Web Spider / Anti-Bot Bypass:** Will never bypass CAPTCHAs, Cloudflare Turnstile, paywalls, or login walls, nor dump unvetted crawled pages directly into active RAG.
7. **Uncapped Auto-Enrolled AI Flashcards & Global Entity Hairball Graphs:** Every AI-generated study card, crawled article, and inferred graph edge passes through a fast human-gated buffer.
8. **Cloud SaaS Hosting Plaintext User Vaults:** Zero developer-hosted plaintext vault servers. (Optional V2 relay is strictly zero-knowledge E2EE.)

---

## 2. Core Product Principles & Trust Invariants

Six non-negotiable architectural and product invariants govern every engineering decision:

1. **Closed-World Source Grounding & Verifiable Citations (NotebookLM Parity Bar):**
   Default Q&A answers strictly from the active notebook's selected sources and explicitly refuses (*"Not covered in your selected sources"*) rather than fabricating from parametric memory. Every claim carries deterministic inline citation chips (`[C1]`) backed by Swift-verified verbatim passages that jump-and-highlight in `<100 ms`. Opt-in *"Allow Model Context"* is visually badged amber (*"Beyond Sources"*).
2. **Sub-50 ms Local-First Core Loop:**
   Navigation, `Cmd+K` hybrid search (`FTS5` + `sqlite-vec` RRF), note opening, PDF citation jumping, FSRS-6 review drills, mastery dashboards, and graph panning run **100% locally with 0 ms LLM dependency**. Before a coding CLI emits its first token, a `<30 ms` local **Instant Grounding Rail** displays the top cited passages immediately.
3. **Zero-Tool Prompt-Injection Isolation (Mode A Security Invariant):**
   Crawled web pages, GitHub docs, and PDFs are untrusted inputs. In v0.1, all BYO coding CLIs execute strictly in **Mode A (`closedWorldNoTools`)**: zero shell/filesystem/network tools, running inside an isolated empty `0555` directory outside the vault and `$HOME`, enforced at the CLI/ACP runtime layer (never merely via prompt instructions).
4. **Two-Database Durability & Plain-Markdown Portability:**
   User prose, YAML frontmatter UUIDs, and `[[wikilinks]]` live canonically as clean UTF-8 `.md` files on disk. Temporal and pedagogical state (FSRS logs, study items, W3C source anchors, curated graph edges, exam attempts) lives canonically in `state/knowledge.sqlite` (never wiped, backed up via append-only JSONL). Derived search indices (`SourceChunk`, `FTS5`, `sqlite-vec`) live in a completely separate, truly disposable `.cache/search-index.sqlite`.
5. **Staging Buffers Everywhere (Signal Purity Over "Auto-Magic"):**
   Auto-crawled pages land in the **Reading Triage Inbox**; AI-drafted flashcards land in the **Card Staging Queue**; upstream doc diffs flag affected artifacts as `stale_pending_review` without silent overwrites; V1.5 AI graph links render as toggleable **Ghost Suggestions**. Fast keyboard triage (`A` accept / `X` dismiss) keeps curation effortless without polluting RAG or causing Anki review burnout.
6. **Subscription Quota & ToS Stewardship:**
   Coding CLIs run strictly via unmodified user-installed binaries on explicit user action (with upfront turn-cost previews such as *"~2 Claude turns"*). Background monitoring (`ETag`/hash diffing, crawl scoring, FSRS math) runs 100% locally. Co-equal `DirectAPIAdapter` (BYOK) in v0.1 and `LocalMLXAdapter` in V1.5 insulate users from quota limits or vendor policy shifts.

---

## 3. System Architecture, Storage Contract, Memory Budget & Packaging

### 3.1 High-Level System Architecture

```mermaid
flowchart TD
    subgraph macOS["macOS Native App (Swift 6, macOS 15+ Apple Silicon)"]
        UI["AppUI Layer (SwiftUI + AppKit TextKit 2 + PDFView + Canvas Graph)"]
        MenuBar["Menu Bar Resident Controller (SMAppService.mainApp)"]
        subgraph Engine["CoreEngine Swift Package (Zero SwiftUI Dependencies)"]
            Orchestrator["Provider Orchestrator and Dual-Lane Governor"]
            Runner["CLIProcessRunner (setpgid + Empty 0555 CWD)"]
            Retrieval["Hybrid Retrieval Engine (FTS5 + sqlite-vec + RRF)"]
            Embedder["Local Embedder (Bundled CoreML bge-small INT8 on ANE)"]
            Ingest["Ingestion and Pin-Watch Engine (Tiers 0-2, PDFKit, Vision)"]
            Study["Study and Graph Engine (swift-fsrs FSRS-6 + W3C Anchorer)"]
            APISeam["Local API Seam (/api/v1 + /ws/v1 via Hummingbird 2 in V1.5)"]
        end
    end

    subgraph Storage["User Vault Directory (Hybrid Canonical Storage)"]
        MD["Canonical Markdown Vault (notes/*.md, sources/*.md, PDFs)"]
        StateDB["state/knowledge.sqlite (Canonical Durable WAL + JSONL Backups)"]
        CacheDB[".cache/search-index.sqlite (Disposable FTS5 + sqlite-vec)"]
    end

    subgraph Backends["Isolated Reasoning Backends (Mode A Zero-Tool Default)"]
        Claude["claude CLI (--safe-mode --tools empty, stream-json)"]
        Agy["agy CLI (agy acp --stdio --sandbox, Swift Host Auto-Deny)"]
        DirectAPI["BYOK Direct HTTPS API (Anthropic / OpenAI / Gemini)"]
        V15LLM["V1.5 Backends (codex app-server, ACP Generic, Local MLX)"]
    end

    subgraph Remote["V1.5 Phone Remote Control (Zero Cloud Infra)"]
        Tunnel["Tailscale Serve (Primary) or Cloudflare Named Tunnel (Secondary)"]
        PWA["Offline-First Mobile PWA (IndexedDB Outbox + Resumable WS)"]
        Shortcut["iOS 1-Tap Apple Shortcut (/api/v1/inbox Scoped Token)"]
    end

    UI --> Engine
    MenuBar --> Engine
    Retrieval --> CacheDB
    Embedder --> CacheDB
    Ingest --> MD
    Ingest --> StateDB
    Ingest --> CacheDB
    Study --> StateDB
    Study --> MD
    Orchestrator --> Runner
    Runner --> Claude
    Runner --> Agy
    Orchestrator --> DirectAPI
    Orchestrator -.-> V15LLM
    APISeam -.-> Tunnel
    Tunnel -.-> PWA
    Tunnel -.-> Shortcut
```

### 3.2 Core Execution Sequence Diagrams

#### A. Mode A Grounded Q&A & Deterministic Citation Verification Flow

```mermaid
sequenceDiagram
    participant U as User (macOS UI)
    participant R as Hybrid Retrieval (SQLite + CoreML)
    participant O as Provider Orchestrator
    participant W as Warm CLI Worker (Mode A, 0555 CWD)
    participant S as Study and Anchor Engine

    U->>R: Submit Notebook Q&A Prompt
    R->>R: Embed query (CoreML ANE) + FTS5 BM25 + sqlite-vec RRF
    R-->>U: Render Instant Grounding Rail (Top 5 passages in <30 ms)
    R->>O: Assemble deterministic [C1]..[Cn] context chunks
    O->>W: Dispatch turn over warm stdio/ACP (zero tools, <50 ms dispatch)
    loop Token Streaming (400-1200 ms TTFT)
        W-->>O: Emit text_delta / thinking_delta
        O-->>U: Stream Markdown + resolve [C#] clickable citation chips
    end
    W-->>O: Emit completed (session_id, usage)
    U->>S: Click [C3] Citation Chip
    S-->>U: Scroll and highlight exact span in Markdown/PDF (<100 ms)
    opt User clicks Save to Note or Stage Flashcard
        S->>S: Verify verbatim quote in SourceChunk.text and slice prefix/exact/suffix
        S-->>U: Persist durable W3C SourceAnchor in state/knowledge.sqlite
    end
```

#### B. "Ping Documentation" Upstream Diff & Surgical Staleness Propagation

```mermaid
sequenceDiagram
    participant Sch as Manual Ping or Background Scheduler
    participant W as Doc Watcher (Local Swift)
    participant Net as Upstream Doc Host
    participant Cache as .cache/search-index.sqlite
    participant State as state/knowledge.sqlite
    participant UI as User Dashboard / Diff UI

    Sch->>W: Trigger Ping for Pinned Source
    W->>Net: HTTP GET/HEAD (If-None-Match ETag, If-Modified-Since)
    alt 304 Not Modified
        Net-->>W: 304 Not Modified (0 parsing, 0 LLM calls)
        W->>State: Update last_pinged_at
    else 200 OK
        Net-->>W: Updated Content
        W->>W: Canonicalize to Markdown + compute full and per-heading SHA-256
        alt Normalized Full SHA-256 Unchanged
            W->>State: Update ETag only (suppress false-positive alert)
        else Substantive Heading Diff Detected
            W->>State: Save new SourceSnapshot (keep old snapshot intact)
            W->>Cache: Re-chunk and re-embed mutated_heading_paths only
            W->>State: Emit SourceSectionsChanged -> W3C 3-tier fuzzy re-anchor
            Note over State: Sim 1.0 = silent intact, 0.85-0.99 = minor_edit, <0.85 = stale_pending_review, missing = source_removed
            State-->>UI: Badge affected Notes, Concepts, and Cards as Stale
            opt User clicks Draft Updated Card (Explicit Action)
                UI->>State: Run 1-shot user-triggered CLI patch + soft FSRS reset min(S, 3d)
            end
        end
    end
```

### 3.3 Native macOS UI & Rendering Stack
- **Application Shell & Navigation:** Swift 6 (strict concurrency checking) + SwiftUI (`NavigationSplitView`, `MenuBarExtra`, command palette `Cmd+K`, flashcard reviewer, triage queues, mastery dashboard).
- **Markdown & Citation Editor:** AppKit `NSTextView` / **TextKit 2** wrapped in `NSViewRepresentable` + incremental `swift-markdown` AST highlighter. Viewport-only layout maintains `<8 ms` keystroke-to-glass latency on 100 KB+ notes with inline `[[wikilinks]]` autocomplete popovers and hoverable `[Source §Section]` citation pills.
- **Source & PDF Viewer:** Native Markdown reader + AppKit `PDFView` (`PDFKit`) with programmatic page/rect highlighting for `<100 ms` citation verification.
- **Knowledge Graph Renderer (`GraphRenderer` Protocol):**
  - **v0.1 & V1.5:** **SwiftUI `Canvas`** rendering a **Layered Topological Prerequisite DAG (Sugiyama layout)** and **Local 2-Hop Ego View** computed on a background Swift actor (60–120 FPS up to ~1,000 nodes with viewport culling and zoom-gated labels).
  - **V2 Scale Upgrade:** Drop-in **Metal (`MTKView`) + GPU Barnes-Hut Compute Shader (`MTLComputeCommandEncoder`)** + CoreText texture label atlas for 10,000+ node global vault graphs without changing domain logic.

### 3.4 Storage Ownership Contract (Binding Reconciliation #1)
To guarantee **zero lock-in** AND **zero accidental study/citation data loss**, storage is strictly partitioned across **three non-overlapping zones** inside the user-selected vault folder:

```text
~/Documents/OpenLearningVault/         # User-chosen portable vault
├── notebooks/
│   └── <notebook-slug>/
│       ├── notebook.toml              # Portable notebook config & watch specs
│       ├── notes/                     # CANONICAL User Markdown notes (YAML id:, [[wikilinks]])
│       └── sources/                   # CANONICAL Archived Markdown snapshots + raw PDFs
├── state/                             # CANONICAL DURABLE RELATIONAL STORE (NEVER WIPED)
│   ├── knowledge.sqlite               # GRDB DatabasePool (WAL): Notebooks, Sources, WatchPolicy,
│   │                                  # SourceSnapshots, SourceAnchors, Concepts, GraphEdges,
│   │                                  # StudyItems, ReviewEvents, ExamSessions, CrawlCandidates
│   └── backups/                       # Periodic append-only JSONL snapshots of ReviewEvents & Cards
└── .cache/                            # TRULY DISPOSABLE & GITIGNORED DERIVED INDEX
    ├── search-index.sqlite            # GRDB WAL: SourceChunks, FTS5, sqlite-vec, NotebookCentroidCache,
    │                                  # ConceptEmbeddingCache, embedding_model_id
    └── temp/                          # Ephemeral PDF thumbnails, temporary crawl downloads
```

| Zone | Authority Status | What Lives Here | Backup / Rebuild Contract |
| :--- | :--- | :--- | :--- |
| **Disk Markdown (`notes/*.md`, `sources/*.md`)** | **Canonical** for note prose, YAML `id:`, `[[wikilinks]]`, and immutable source snapshot text | User notes, archived doc snapshots, raw PDFs | Portable UTF-8 files; synced via debounced `FSEvents` (150 ms) tracking `(path, mtime_ns, sha256)` to ignore self-writes and reconcile external Obsidian/VS Code edits; atomic saves via `FileManager.replaceItemAt`. |
| **`state/knowledge.sqlite`** | **Canonical** for all temporal, pedagogical, anchor, and curated graph state | `Notebook`, `Source`, `WatchPolicy`, `SourceSnapshot` metadata, `SourceAnchor`, `Concept`, `GraphEdge` (curated/rejected), `StudyItem`, `ReviewEvent`, `ExamSession`, `ExamAttempt`, `CrawlJob`, `CrawlCandidate` | **NEVER deleted on re-index or embedding upgrade.** SQLite WAL (`synchronous = NORMAL`). Periodic append-only JSONL export in `state/backups/` ensures Git/Time Machine backups never lose FSRS history. |
| **`.cache/search-index.sqlite`** | **Derived / Disposable** | `SourceChunk`, `FTS5` BM25 index, `sqlite-vec` SIMD vectors, `NotebookCentroidCache`, `ConceptEmbeddingCache`, `embedding_model_id` & `embedding_dim` metadata | Safe to delete at any time (`.gitignore`d). Deterministically rebuilt in background from `notes/*.md`, `sources/*.md`, and `state/knowledge.sqlite` (e.g., when upgrading embedding models). |

- **SQLite & Vector Stack:** Statically link custom SQLite amalgamation + **`sqlite-vec`** (ARM NEON SIMD, `int8` scalar quantization + `float32` top-50 rescore) under **`GRDB.swift`** `DatabasePool` (WAL mode, `mmap_size` dynamically bounded to 64–128 MB on 16 GB Macs). Notebook-scoped brute-force SIMD scan over 500–20,000 chunks delivers **100% exact recall in `<2 ms`**, fused with parallel `FTS5` BM25 via **Reciprocal Rank Fusion (`k = 60`)** in **`<15 ms` p95**. (`USearch` HNSW reserved as V2 escape hatch past ~500k chunks.)
- **Local Embedding Stack (Binding Reconciliation #6):**
  - **v0.1 Default:** Bundled **CoreML `bge-small-en-v1.5` INT8** (~65 MB in app bundle, 384-d, executes on Apple Neural Engine with zero GPU contention and zero first-run network dependency; `<150 MB` RAM). Chunker enforces **max `<= 400` tokens/chunk** with heading overlap to respect the model's 512-token context limit. `FTS5` lexical search is active at `t = 0`.
  - **V1.5 Optional Upgrade:** One-click Settings switch to **`MLXEmbedders`** (`nomic-embed-text-v1.5` Q8, 8K context, 512-d MRL, ~130–270 MB download, or `Qwen3-Embedding-0.6B`), triggering a clean background rebuild of `.cache/search-index.sqlite` only.

### 3.5 Four-State Apple Silicon Memory Lifecycle Contract (Binding Reconciliation #3)
Designed around a **16 GB MacBook Air floor** so `open-learning-notes` stays genuinely lightweight alongside IDEs, browsers, and Docker:

| System State | Active Components | Target RSS Ceiling (16 GB Air) | Lifecycle & Eviction Rules |
| :--- | :--- | :---: | :--- |
| **State 1: Deep Idle (`.accessory` Menu-Bar Mode)** | Hummingbird 2 listener (V1.5), GRDB idle handles, `NSBackgroundActivityScheduler` | **`<= 80 MB` RAM**<br>(`<0.2%` CPU) | Immediately on last window close (or 2 min after last V1.5 phone remote run): tear down SwiftUI/AppKit windows, reap all warm CLI workers, call `MLX.GPU.clearCache()` / release CoreML embedder session, destroy any `WKWebView` instances, call `PRAGMA shrink_memory`. |
| **State 2: Active Reading, Notes & Search** | AppUI + TextKit 2 + `PDFView` + SQLite WAL + Bundled CoreML `bge-small` INT8 | **`<= 450 MB` RAM** | Lazy-load embedder off main thread; bounded SQLite cache & mmap. |
| **State 3: Active Grounded Q&A (Warm CLI)** | State 2 + Persistent Warm CLI Worker (`claude` or `agy acp`) | **`<= 1.0 GB` RAM** | Strictly **1 warm CLI worker on `<= 16 GB` Macs** (up to **2 LRU workers on `>= 24 GB` Macs**). Auto-recycle worker after **20 turns**, **10 min idle**, or worker **RSS > 400 MB**. |
| **State 4: Peak Transient (V1.5 SPA Crawl or Optional Local MLX LLM)** | State 3 + max 2 ephemeral `WKWebView`s **OR** on-demand 4-bit MLX model | **`<= 1.5 GB` (Standard)**<br>**`<= 2.8 GB` (Local MLX)** | **Zero idle `WKWebView` pool:** instantiate at most **2 ephemeral `WKWebView`s** (`nonPersistent()`, `WKContentRuleList` blocking media/trackers) per Tier-3 crawl job and destroy immediately on job end. Mutually exclude local MLX LLM and Tier-3 crawling under `DispatchSource.makeMemoryPressureSource` (`.warning`/`.critical` immediately sheds MLX weights and idle CLI workers). |

### 3.6 Packaging, Distribution & Background Helper
- **Signing & Channel:** **Apple Developer ID Application** certificate + **Hardened Runtime (`--options runtime`)** + **`notarytool` Notarization & Stapling**, distributed via direct `.dmg`/`.zip` and **Homebrew Cask**, with **Sparkle 2** EdDSA-verified auto-updates. Inside-out signing covers all embedded frameworks, Sparkle XPC helpers, and native libraries.
- **No Dangerous Entitlements:** Never enable `allow-dyld-environment-variables` or `disable-library-validation`. Declare explicit TCC usage strings (`NSLocalNetworkUsageDescription` for V1.5 LAN/Bonjour, `NSDocumentsFolderUsageDescription` / `NSDesktopFolderUsageDescription` if vault resides there).
- **Menu-Bar Resident Process (`SMAppService.mainApp`):** In v0.1 and V1.5, the single `.app` registers optionally as a Login Item via `SMAppService.mainApp.register()` and runs an `NSStatusItem` / `MenuBarExtra` showing live status (*"Ready • 2 Docs Updated"*). Closing the last window switches `NSApp.setActivationPolicy(.accessory)` (hides Dock icon, enters State 1 Deep Idle `<= 80 MB`) while keeping scheduled local doc pings (and V1.5 phone server) alive. Explicit `Cmd+Q` warns if a phone session or crawl is active. Because `CoreEngine` has zero SwiftUI dependencies, extracting it into an `SMAppService.agent` LaunchAgent (surviving `Cmd+Q`) is a clean V2 refactor. Never use root `SMAppService.daemon`.

---

## 4. BYO LLM Backend Architecture, Schema Contract, Latency & Security/ToS Model

### 4.1 Provider Phasing & Technical Matrix
All coding CLIs are invoked directly from Swift via `Foundation.Process` / `posix_spawn`—embedding zero Node.js or Python runtimes inside `open-learning-notes`.

| Provider Adapter | Phase | Warm Interactive Transport | Structured JSON Path | Mandatory Mode A Lockdown (Binding #2) | Auth / Health Probe (`<= 5 s`) | Warm Dispatch / TTFT |
| :--- | :---: | :--- | :--- | :--- | :--- | :--- |
| **`ClaudeCodeAdapter`** (`claude`) | **v0.1** | `claude -p --input-format stream-json --output-format stream-json --include-partial-messages --verbose --safe-mode --tools "" --strict-mcp-config --disable-slash-commands` | `claude -p --output-format json --safe-mode --tools "" --no-session-persistence --json-schema <str>` | `--tools "" --safe-mode --strict-mcp-config --disable-slash-commands` + empty `0555` `cwd`. **NEVER pass `--bare`** (skips Keychain/OAuth and breaks Pro/Max/Ultra subscribers). | `claude auth status --json` (~420 ms; checks `loggedIn`) | `<30 ms` dispatch + ~500–1200 ms TTFT |
| **`AntigravityAdapter`** (`agy`) | **v0.1** | **`agy acp --stdio --sandbox --disable-telemetry`** (JSON-RPC 2.0; Swift ACP host programmatically **auto-denies 100% of tool/fs/terminal requests**) | `agy -p --output-format json --json-schema <file> --sandbox --mode plan --disable-slash-commands` *(Subject to Sprint 0 Spike S0-1 runtime tool-block verification; fallback: `agy acp` + Swift JSON repair)* | Empty `0555` `cwd` + `--sandbox` + **ACP host hard tool auto-deny** (never rely on prompt-only refusal over raw `stream-json` for untrusted crawled text). | `agy models` (~585 ms; returns 26 live models incl. Gemini 4, Gemini 3.8 Flash, Claude 5.5) | `<50 ms` dispatch + ~400–1000 ms TTFT |
| **`DirectAPIAdapter`** (BYOK HTTPS) | **v0.1** | Native `URLSession` SSE (`asyncBytes`) to Anthropic / OpenAI / Gemini APIs | Native API `response_format` / Structured Outputs | Zero `tools` declared in API request payload | Lightweight model-list / key check (Keychain-stored user API key) | ~250–600 ms TTFT |
| **`CodexAdapter`** (`codex`) | **V1.1 / V1.5** | `codex app-server` (JSON-RPC 2.0 `stdio`: `thread/start`, `thread/resume`, `turn/start` for true token deltas; prefer direct native Rust binary over Node shim when healthy) | `codex exec --json --sandbox read-only --ephemeral --skip-git-repo-check --cd <empty-0555> --output-schema <file> -o <out>` | `--sandbox read-only --ephemeral --skip-git-repo-check --cd <empty-0555>` | `codex login status` + bounded 5 s probe catching `SIGKILL/137` or Node shim hangs | `<30 ms` dispatch + ~500–1200 ms TTFT |
| **`ACPGenericAdapter`** (`gemini`, `opencode`, etc.) | **V1.5** | `<cli> acp` JSON-RPC 2.0 `stdio` | Prompt-injected strict schema + Swift validator + 1 repair retry | Empty `0555` `cwd` + ACP host auto-denies all tool permissions | Binary probe + ACP `initialize` handshake | `<50 ms` dispatch + provider TTFT |
| **`LocalMLXAdapter`** | **V1.5** | `mlx-swift-lm` (4-bit `Qwen3-1.7B`/`4B` on-demand, auto-unloaded after 5 min idle) + `@available(macOS 26, *)` Apple `FoundationModels` (`@Generable`) | Constrained JSON / `@Generable` | 100% in-process text generation; zero tools | Local weight cache check / `SystemLanguageModel.default.availability` | 150–600 ms TTFT |

### 4.2 Unified Swift 6 Provider Contract & Hardened `CLIProcessRunner`

```swift
public enum ProviderKind: String, Codable, Sendable, CaseIterable {
    case claudeCode, antigravity, directAPI            // v0.1
    case codex, acpGeneric, localMLX                   // V1.1 / V1.5
}

public enum ExecutionTrustMode: Sendable {
    /// Mandatory v0.1 default: zero tools, empty 0555 cwd, deterministic [C#] chunk injection.
    case closedWorldNoTools
    /// V1.5 opt-in Deep Research: read-only file tools strictly confined to readOnlyRoot.
    case readOnlyWorkspace(readOnlyRoot: URL)
}

public struct TurnRequest: Sendable {
    public let turnID: UUID
    public let notebookID: UUID
    public let sessionID: String?
    public let modelID: String?
    public let fallbackModelIDs: [String]
    public let effort: ReasoningEffort                 // .low | .medium | .high | .max
    public let trustMode: ExecutionTrustMode
    public let systemPrompt: String
    public let userPrompt: String                      // Carries <source_chunks> [C1]..[Cn]
    public let strictJSONSchema: Data?                 // OpenAI-strict subset JSON Schema
    public let timeoutSeconds: TimeInterval
}

public enum LLMStreamEvent: Sendable {
    case sessionInitialized(sessionID: String, model: String?)
    case thinkingDelta(String)
    case textDelta(String)
    case toolActivity(name: String, summary: String, allowed: Bool)
    case structuredOutput(Data)
    case warning(code: String, message: String)
    case completed(sessionID: String?, usage: TokenUsage?, durationMs: Int)
}

public protocol LLMProviderAdapter: Actor {
    var kind: ProviderKind { get }
    var capabilities: ProviderCapabilities { get }
    func healthCheck() async -> ProviderHealth
    func warmUp(notebookID: UUID, trustMode: ExecutionTrustMode, modelID: String?) async throws
    func streamTurn(_ request: TurnRequest) -> AsyncThrowingStream<LLMStreamEvent, Error>
    func generateStructured<T: Decodable & Sendable>(_ request: TurnRequest, as type: T.Type) async throws -> (value: T, usage: TokenUsage?)
    func cancel(turnID: UUID) async
    func shutdown() async
}
```

**Hardened `actor CLIProcessRunner` Mandatory Invariants:**
1. **Login-Shell `PATH` Discovery:** Cached once at launch via bounded `$SHELL -lc 'printf "%s" "$PATH"'` (2 s timeout) merged with `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`, plus user-editable binary path overrides in Settings.
2. **Zero-Orphan Process-Group Teardown:** Spawn every child in its own process group (`setpgid`). Cancellation, idle reap, memory pressure, or `NSApplication.willTerminateNotification` executes `SIGINT` (500 ms) -> `SIGTERM` (500 ms) -> `SIGKILL` to `-pgid`, reaping Node/shell shims and child binaries together.
3. **Environment & CWD Hardening:** In Mode A, `currentDirectoryURL` is always `~/Library/Caches/open-learning-notes/sandbox-empty` (mode `0555`, verified empty). Pass minimal sanitized environment (`HOME`, resolved `PATH`, `LANG=en_US.UTF-8`, `NO_COLOR=1`, `TERM=dumb`, HTTP proxy vars if set).
4. **Framed NDJSON & Diagnostics:** Bounded `stdout` line buffer (4 MB max/line), ignoring non-JSON startup banners/spinners, plus an 8 KB `stderr` ring buffer to classify `SIGKILL` (`137`), Gatekeeper blocks, `403` auth/ToS rejections, and `429` quota windows into typed `ProviderError` cases.

### 4.3 Universal Strict JSON Schema Contract (Binding Reconciliation #5)
Every structured generation payload (`FlashcardBatch`, `StaleCardPatch`, V1.5 `MicroExam`, `RubricGrade`, `GraphSuggestionBatch`) MUST conform to the **Common Lowest-Denominator OpenAI-Strict JSON Schema Profile**:
- `"additionalProperties": false` on every object.
- Every declared property listed in `"required"` (representing optional fields explicitly as nullable unions, e.g., `["string", "null"]`).
- Flat, bounded arrays (e.g., max 15 candidate flashcards per batch) to prevent output truncation.
- `generateStructured` passes the schema via native CLI/API flags (`claude --json-schema`, `agy --json-schema`, V1.5 `codex --output-schema`), validates via Swift `JSONDecoder`, and runs **at most 1 automatic repair turn** passing the exact decode error back to the model if validation fails.

### 4.4 Five-Layer "Ultra-Fast" Latency Stack & Dual-Lane Concurrency Governor
1. **Instant Local Pre-Answer Rail (`<30 ms`):** FTS5 + `sqlite-vec` RRF renders the top 5 cited source passages and matching notes immediately on submit.
2. **Persistent Warm Worker Pool (`<50 ms` dispatch):** Eliminates 1.5–4.0 s cold CLI bootstrap via long-lived `claude --input-format stream-json` or `agy acp --stdio` workers (1 worker on `<= 16 GB` Macs, max 2 LRU on `>= 24 GB`, recycled at 20 turns / 10 min idle / 400 MB RSS, reaped on window close).
3. **True Token Streaming (`400–1200 ms` TTFT):** Incremental Markdown rendering with progressive `[C#]` badge resolution.
4. **Fast vs. Deep Model Tiering:** Default Q&A and flashcard drafting route to fast/low-effort tiers (`sonnet` + `--effort low`, `gemini-3.8-flash-low`); deep synthesis and V1.5 rubric grading route to high-reasoning tiers (`opus`, `gemini-4-neon-high`).
5. **Dual-Lane Concurrency Governor & Memoization:**
   - **Interactive Lane (`concurrency = 1`):** User Q&A and active review actions; always preempts background batch work.
   - **User-Triggered Batch Lane (`concurrency = 1`, pausable):** Flashcard pack drafting, stale-card patch drafting, V1.5 exam/graph generation.
   - **Content-Hash Memoization:** Cache `(source_content_sha256, prompt_template_version, schema_version)` in `state/knowledge.sqlite` so unchanged sections are never re-billed.

### 4.5 Subscription ToS Red Lines & Quota Stewardship (Binding Reconciliation #5)

| Practice | Policy / Enforcement Reality | `open-learning-notes` Hard Rule |
| :--- | :--- | :--- |
| **Harvesting/replaying OAuth tokens** (`~/.claude/.credentials.json`, Keychain, `~/.codex/auth.json`, Antigravity keyring) | Explicitly prohibited & actively blocked (server-side 400/401/403 bans; linked account blast radius) | **HARD RED LINE — PROHIBITED.** Never read, parse, store, or proxy vendor OAuth credentials. |
| **Unattended background daemons invoking consumer coding CLIs** (24/7 doc-ping/crawl summarization) | High ToS/abuse-filter risk & burns user's shared 5-hour coding quota | **PROHIBITED on BYO coding subscriptions.** All background doc pings, crawls, relevance scoring, and FSRS run 100% locally. CLI synthesis is **strictly user-triggered** with an upfront turn-cost preview (*"Draft Study Pack (~2 Claude turns)"*), unless user configures Local MLX (V1.5) or a BYOK metered API key. |
| **User-initiated invocation of unmodified official local CLI binaries** | Permitted/sanctioned local automation; CLI manages its own auth | **Primary v0.1 BYO Path** (`claude`, `agy`). Surface 429/5-hour quota warnings cleanly with 1-click failover to secondary provider or BYOK Direct API. |
| **Direct Metered API Keys (BYOK) & Local MLX** | 100% commercial-safe & sanctioned | **First-Class Co-Equal Adapter from Day 1 (`DirectAPIAdapter`)** + `LocalMLXAdapter` in V1.5. |

---

## 5. Detailed Functional Requirements (`FR-*`) & Testable Acceptance Criteria

### Epic 1: NotebookLM-Parity Grounded Q&A & Verifiable Inline Citations

- **`FR-1.1` Notebook Workspace, Source Toggling & Trust Tiers (`v0.1`, `P0`)**
  - Users organize learning into isolated `Notebook`s. Each source has a live checkbox toggle (checked/unchecked for Q&A scope without deleting from vault) and an explicit **Corpus Trust Tier**: Tier 1 `pinned_authoritative` (official docs/specs, boosted in retrieval), Tier 2 `supplemental_reading` (promoted crawled articles, clearly badged *Supplemental*), and Tier 3 `user_note` (user Markdown notes, included via opt-in *"Include My Notes"* toggle).
  - *Acceptance Criteria:* Toggling a source off removes its chunks from subsequent hybrid retrieval within `<50 ms`; selecting *"Pinned Docs Only"* restricts 100% of injected `[C#]` chunks to `trust_tier == pinned_authoritative`.

- **`FR-1.2` Instant Local Pre-Answer Grounding Rail (`v0.1`, `P0`)**
  - On submitting any Q&A prompt, the app runs local FTS5 + `sqlite-vec` RRF retrieval and immediately displays the top 5 matching passages (title, heading path, trust tier badge, verbatim snippet) in a collapsible Grounding Rail while the LLM streams.
  - *Acceptance Criteria:* Grounding Rail populates in `<= 30 ms` p95 (for notebooks up to 20,000 chunks) even when the network is disconnected or the CLI is cold-starting.

- **`FR-1.3` Closed-World Strict Grounding & Explicit Refusal (`v0.1`, `P0`)**
  - Default mode is `strict_grounded`: system prompt and `<source_chunks>` framing restrict answers strictly to injected `[C1]..[Cn]` chunks. If the answer is absent, the response states explicitly *"Not covered in your selected sources"* and suggests unchecked/related notebook items. An explicit per-query or per-notebook `augmented` toggle allows parametric model knowledge, visibly badged amber (*"Beyond Sources"*).
  - *Acceptance Criteria:* In a 25-question adversarial benchmark where 10 questions ask about facts absent from active sources, `strict_grounded` mode refuses cleanly on `>= 95%` of unanswerable queries without fabricating citations; `augmented` mode displays the *"Beyond Sources"* badge on every non-cited answer block.

- **`FR-1.4` Deterministic `[C#]` Inline Citations & `<100 ms` Highlight Jump (`v0.1`, `P0`, Binding #4)**
  - Inline `[C#]` markers in streamed Markdown render as interactive clickable pills (`[Swift Concurrency §Reentrancy]`). Clicking a pill opens the source pane side-by-side, scrolls directly to the exact passage (Markdown heading/char span or `PDFView` `PDFPage` + rect highlight), and flashes a subtle highlight. Any `[C#]` ID outside the injected chunk map is flagged/stripped by Swift validation—never rendered as a dead link.
  - *Acceptance Criteria:* Clicking any rendered citation pill opens and highlights the supporting passage in `<= 100 ms` p95 for both Markdown and multi-hundred-page PDFs; `0%` of rendered citation pills point to nonexistent chunk IDs.

- **`FR-1.5` Active Reading & Q&A Conversion Actions (`v0.1`, `P1`, Binding #4)**
  - Highlighting text in the Source Reader or clicking actions on a Q&A response offers: *Ask About Selection*, *Clip to Note (with live citation pill)*, *Draft Flashcard to Staging*, and *Explain Why*. When converting a Q&A citation or selection into a persistent `Note` or `StudyItem`, Swift deterministically verifies the verbatim quote substring inside `SourceChunk.text` (falling back to best sentence/chunk bounds if slightly paraphrased) and writes a canonical W3C `SourceAnchor` (`quote_exact`, `quote_prefix` ~64 chars, `quote_suffix` ~64 chars, `char_start`, `char_end`, `heading_path`) into `state/knowledge.sqlite`.
  - *Acceptance Criteria:* `100%` of persisted `SourceAnchor`s match verbatim substrings in their referenced `SourceSnapshot` Markdown without relying on LLM-generated character offsets.

- **`FR-1.6` Opt-In Read-Only Workspace Deep Research — Mode B (`V1.5`, `P1`)**
  - Explicit user-invoked *"Deep Research"* button on a pinned local codebase or spec folder executes read-only file inspection (`claude --restricted --tools "Read,Grep,Glob" --add-dir <dir> --safe-mode`, `codex --sandbox read-only`, or `agy acp` approving only `fs/read_text_file` within the pinned root), surfacing live file-read activity and hard turn caps (`--max-turns`).
  - *Acceptance Criteria:* Zero write/shell/network tool calls are permitted; attempting path traversal outside `readOnlyRoot` is deterministically rejected; returned file+quote references pass Swift substring verification before rendering as citations.

---

### Epic 2: Ping Documentation (Unified Pin + Live Watch & Surgical Staleness)

- **`FR-2.1` Pin Authoritative Documentation (`v0.1`, `P0`)**
  - Users pin canonical docs via URL, GitHub repo path (`org/repo/tree/branch/docs`), `llms.txt` root, or local Markdown/PDF file into a notebook as Tier 1 `pinned_authoritative`. Each pinned source supports `version_mode`: `rolling_latest` (eligible for upstream pings) or `version_pinned` (locked to a fixed snapshot or git tag/SHA).
  - *Acceptance Criteria:* Pinning a site exposing `/llms.txt` parses its structured Markdown link tree in `<2 s` and displays a selectable checklist of sections; pinning a GitHub `/docs` path pulls raw `.md`/`.mdx` via GitHub Trees API with zero HTML nav chrome.

- **`FR-2.2` Cheap-First Conditional HTTP Ping & Section Hashing (`v0.1`, `P0`)**
  - Users trigger *"Ping Now"* per source/notebook (and scheduled local pings in background when menu-bar app is running via `NSBackgroundActivityScheduler` in V1.5 / optional basic timer in v0.1). Pipeline executes: (1) `HEAD`/`GET` with `If-None-Match` (`ETag`) and `If-Modified-Since` -> on `304`, stop immediately (`0` parsing, `0` LLM calls); (2) on `200`, canonicalize to Markdown stripping volatile chrome/timestamps and compute full SHA-256 -> if unchanged, update `ETag` and suppress false-positive alerts; (3) compute per-heading (`H1`/`H2`/`H3`) SHA-256 hashes and persist a new immutable `SourceSnapshot`.
  - *Acceptance Criteria:* Unchanged docs returning `304` complete in `<50 ms` network RTT with `0` SQLite chunk writes and `0` CLI calls; dynamic sites returning `200` with only a changed footer timestamp produce `0` false-positive staleness notifications.

- **`FR-2.3` `SourceSectionsChanged` Event & W3C Fuzzy Re-Anchoring (`v0.1`, `P0`, Binding #4)**
  - On substantive heading hash changes, the watcher emits `SourceSectionsChanged(source_id, old_snapshot_id, new_snapshot_id, mutated_heading_paths, removed_heading_paths)`. The engine: (1) re-chunks and re-embeds *only* `mutated_heading_paths` in `.cache/search-index.sqlite`; (2) runs 3-tier W3C `TextQuoteSelector` fuzzy re-anchoring (`exact+prefix+suffix` -> `exact` -> `diff-match-patch`) *only* on `SourceAnchor`s inside mutated/removed headings:
    - Similarity `== 1.0` (moved only): silently update offsets (`anchor_status = intact`).
    - Similarity `0.85 <= sim < 1.0` (copyedit): update anchor + subtle info badge (`minor_edit`).
    - Similarity `< 0.85` (substantive change): flag anchor + linked `Note`s, `Concept`s, and `StudyItem`s as `stale_pending_review`, storing `previous_quote_exact`.
    - Heading/quote deleted or HTTP 404: preserve previous `SourceSnapshot` intact and mark `source_removed` (orphaned).
  - *Acceptance Criteria:* Mutating 1 paragraph in a 50-section doc re-embeds only that section's chunks (`<100 ms`), keeps anchors in the other 49 sections `intact`, flags only cards/notes citing the edited paragraph, and retains the previous `SourceSnapshot` file on disk until all referencing `stale_pending_review`/`source_removed` anchors are resolved.

- **`FR-2.4` Human-Gated Staleness Resolution & Soft FSRS Reset (`v0.1`, `P0`)**
  - Stale cards and notes are **never silently overwritten**. A dedicated *"Upstream Updates"* inbox (and inline stale banner during review) renders a side-by-side diff (`previous_quote_exact` vs. new section text) alongside the user's card/note. Clicking **"Draft Updated Card (~1 turn)"** invokes the BYO CLI (strictly user-triggered) using the `StaleCardPatch` schema to propose a revision. On approval:
    - *Minor wording fix:* preserve existing FSRS Stability `S` and due date.
    - *Substantive semantic/API change:* apply a **soft stability reset** (`S_new = min(S, 3 days)`) and schedule immediate re-learning while preserving full historical `ReviewEvent` rows.
  - *Acceptance Criteria:* Approving a substantive card update updates `StudyItem`, clears `stale_pending_review`, preserves all prior `ReviewEvent` rows, and clamps `fsrs_stability <= 3.0` days.

- **`FR-2.5` Scheduled Digest & Tier-1/Tier-2 Contradiction Alerts (`V1.5`, `P1`)**
  - Background `NSBackgroundActivityScheduler` respects battery/Low Power Mode with jittered per-source cadences (`manual | daily | weekly | on_release`), surfacing a quiet daily/weekly *"Documentation Digest"* badge (opt-in immediate macOS notification per pinned doc). When a promoted Tier 2 supplemental article contradicts a Tier 1 pinned doc during Q&A, surface a `contradicts` edge suggestion rather than blending claims silently.
  - *Acceptance Criteria:* Background scheduler runs `0` pings while macOS Low Power Mode is active (unless user clicks *"Ping Now"*) and triggers `0` coding-CLI subprocesses automatically.

---

### Epic 3: Auto-Crawl Readings & Anti-Pollution Triage Inbox

- **`FR-3.1` Five-Tier Deterministic Extraction Waterfall (`v0.1` Tiers 0–2 & 4; `V1.5` Tier 3, `P0`)**
  - Ingests content cleanest-first:
    - **Tier 0 (`v0.1`):** Probe `/llms.txt`, `/llms-full.txt`, `<url>.md`, and `Accept: text/markdown`.
    - **Tier 1 (`v0.1`):** Stream `sitemap.xml` / RSS / Atom (`XMLParser`) and GitHub raw `/docs` trees.
    - **Tier 2 (`v0.1`):** Concurrent `URLSession` (HTTP/2+3) + Readability/Defuddle + Turndown (GFM tables, fenced code languages, `H1`–`H6` hierarchy preserved) via lightweight `JavaScriptCore` / `SwiftSoup` (`<150 ms/page`).
    - **Tier 3 (`V1.5`):** Ephemeral on-demand `WKWebView` pool (max 2 instances, `nonPersistent()`, `WKContentRuleList` blocking images/videos/fonts/trackers, 500 ms DOM settle, 8 s hard timeout, destroyed immediately on job completion) triggered only for SPA shells (`<250` extracted chars with `>30 KB` script payload or explicit *"Render JS"* toggle).
    - **Tier 4 (`v0.1`):** Native `PDFKit` fast text extraction -> if scanned/low-density/scrambled columns, render pages offscreen (200–300 DPI) and run Apple Vision OCR on ANE (`VNRecognizeTextRequest` `.accurate` on macOS 15; progressive `@available(macOS 26, *)` `RecognizeDocumentsRequest` preserving tables/lists/reading order), emitting `<!-- page:N -->` markers.
    - **Anti-Bot / CAPTCHA Hard Stop (`v0.1`):** On HTTP 403/429 or Turnstile/CAPTCHA/login markers, halt immediately and mark `needs_manual_capture` with a 1-click *"Open in Browser / Paste Markdown"* fallback.
  - *Acceptance Criteria:* HTML code blocks retain language fences (`swift`, `rust`, etc.); scanned 10-page PDFs extract searchable page-anchored Markdown locally without network calls; CAPTCHA-gated pages stop in 1 attempt with zero retry loops.

- **`FR-3.2` Hard Crawl Budgets, Politeness & Near-Duplicate Hygiene (`v0.1`, `P0`, Binding #6)**
  - Every `CrawlJob` enforces strict hard caps: `max_depth` default `1` (hard cap `2` in v0.1), `max_pages` default `20` (hard cap `100`), `max_response_size` `5 MB`, `max_total_mb` `25 MB`, politeness `<= 1 req/sec/host` honoring `robots.txt` (`Crawl-Delay`), global concurrency `<= 3`, per-page timeout `15 s`. Canonicalize URLs (strip `utm_*`, `fbclid`, `#fragments`), auto-deny trap paths (`/login`, `/search`, `/tag/`, `/page/\d+`), drop stubs (`<180` readable words or `>65%` link-text ratio), and deduplicate by canonical URL, text SHA-256, and **64-bit SimHash (Hamming distance `<= 3`)**.
  - *Acceptance Criteria:* Running a crawl against a site with 500 links terminates deterministically at `<= max_pages` (default 20), respects `robots.txt` disallows 100% of the time, and drops mirrored/version-duplicated pages matching SimHash distance `<= 3`.

- **`FR-3.3` Zero-CLI Local Semantic Relevance Gate (`v0.1`, `P0`)**
  - Every surviving crawled page is embedded locally (title + headings + first ~350 tokens via bundled CoreML `bge-small-en-v1.5`) and scored by cosine similarity against the **Notebook Centroid Embedding** (mean of pinned docs + verified concepts). Pages below threshold `tau` (default `0.55`, user-adjustable) are auto-filtered out locally.
  - *Acceptance Criteria:* Evaluating 20 crawled pages completes in `<1.5 s` total with **`0` BYO coding-CLI calls** and assigns a deterministic `relevance_score` (`0.0–1.0`) plus top-3 matched `Concept` tags to every candidate.

- **`FR-3.4` Quarantined Reading Triage Inbox (`v0.1`, `P0`)**
  - Surviving pages enter `CrawlCandidate` (`triage_status = pending_triage`) and remain **100% invisible to Q&A RAG, FSRS, Graph, and coding CLIs**. Users triage rapidly via keyboard (`A` Promote Supplemental, `P` Promote & Pin, `L` Save for Later, `X` Dismiss, `M` Mute Domain). Only explicitly pinned official doc-tree subpaths allow an opt-in *"Auto-promote under this doc root"* checkbox (default OFF).
  - *Acceptance Criteria:* Querying Q&A immediately after a crawl finishes retrieves `0` chunks from `pending_triage` candidates; pressing `A` promotes a candidate to Tier 2 `supplemental_reading` and indexes its chunks into `.cache/search-index.sqlite` within `<500 ms`.

- **`FR-3.5` Depth-2 Exploratory Related-Reading Crawl (`V1.5`, `P1`)**
  - Discovers outbound technical references ("See Also", linked RFCs, arXiv papers, official blog explainers) from pinned sources/notes up to depth 2, utilizing the ephemeral `WKWebView` fallback for JS-rendered pages and routing 100% of discoveries into `CrawlCandidate`.
  - *Acceptance Criteria:* `100%` of exploratory discoveries land in `pending_triage` (never auto-promoted), and `WKWebView` helper memory returns to `0 MB` within 5 s of job completion.

---

### Epic 4: Evidence-Based Study Primitives (Anti-Burnout Mastery Loop)

- **`FR-4.1` Citation-Grounded Atomic Flashcards & Mandatory Card Staging Queue (`v0.1`, `P0`)**
  - Users trigger **"Draft Cards (~1 turn)"** on selected source sections, highlights, or notes (never auto-run in background on CLI subscriptions). The CLI outputs 5–12 structured JSON candidates (`flashcard_qa`, `flashcard_cloze`, `contrast_card`, `code_prediction`), each carrying `(chunk_id, verbatim_quote, concept_slug, bloom_level)`.
  - Swift runs: (a) deterministic quote -> `SourceAnchor` verification, (b) **Matuschak Prompt Quality Linter** (flags vague *"describe X"* prompts, >3-item list dumps, or giveaway clozes), and (c) local embedding semantic dedupe against existing active cards (cosine `>= 0.88` flagged as duplicate).
  - All candidates land in **`enrollment_status = staged_candidate`** (Card Staging Queue). Users swipe/press `A` (Activate), `E` (Edit), or `X` (Reject).
  - *Acceptance Criteria:* Generating cards adds `0` items directly to the active FSRS queue until ratified; every active AI-drafted card has `>= 1` verified `SourceAnchor` displaying a collapsible verbatim quote + 1-click source jump.

- **`FR-4.2` Native `swift-fsrs` FSRS-6 Interleaved Daily Review Queue (`v0.1`, `P0`, Binding #6)**
  - Embeds `open-spaced-repetition/swift-fsrs` using **FSRS-6 default parameters** (`0 ms` LLM dependency, 100% local/offline).
  - **Anti-Burnout Controls:** Configurable **daily new-card cap** (default `15/day`), **target retention slider** (`80%–95%`, default `90%`) with live estimated daily review-time preview, **sibling burying** (`sibling_group_id`), **interleaved mixing** across concepts/notebooks (pairing `contrasts_with` concepts once `S > 1 d`), and **Leech Detection** (cards lapsed `>= 4` times auto-flagged `leech` with CTA *"Inspect Concept / Rewrite Prompt"* instead of endless failure loops).
  - **Keyboard-First Review UX + Confidence Capture:** `Space` reveal, `1–4` (*Again / Hard / Good / Easy*), optional pre-reveal confidence tap (`Guess = 0.25`, `Unsure = 0.60`, `Certain = 0.95`) logging immutable `ReviewEvent` rows (keyed by ULID) to `state/knowledge.sqlite`.
  - *Acceptance Criteria:* Card flip, rating commit, FSRS-6 next-interval calculation, and next-card load complete in `<= 10 ms` p95 with zero network activity; daily queue strictly enforces the configured new-card cap.

- **`FR-4.3` Notebook Mastery Summary & Retention Forecast Dashboard (`v0.1`, `P1`)**
  - 100% local SQLite view (`<20 ms`) showing: (1) Concept Mastery breakdown (*Mastered / Consolidating / Fragile / Unexplored / Stale*), (2) 7-day and 30-day predicted review workload & aggregate retrievability forecast, and (3) **"What to Study Next" Frontier** ranking (a) Stale Mastered Concepts, (b) Weak Prerequisites, and (c) Due High-Value Reviews.
  - *Acceptance Criteria:* Dashboard renders in `<= 20 ms` p95 on a notebook with 500 concepts and 5,000 `ReviewEvent`s; clicking any Frontier item opens the exact filtered review queue or upstream diff view.

- **`FR-4.4` Adaptive Micro-Exams, 3-Min Pre-Test Diagnostics & Calibration Telemetry (`V1.5`, `P1`)**
  - **3-Min Pre-Test Diagnostic (3–5 questions):** Optional pre-reading test on a newly pinned doc harnessing the forward-testing effect and warming stability for already-known concepts.
  - **Targeted Micro-Exam (5–10 questions, Bloom *Apply / Analyze / Evaluate*):** Combines MCQs (graded locally in `0 ms`) and short-answer debugging/compare-contrast scenarios backed by pre-generated criterion rubrics anchored to `SourceAnchor`s. All free-response answers in an exam are **batch-graded in 1 single structured CLI turn** returning per-criterion pass/partial/fail, verbatim citations, misconception diagnosis, and 1-click *"Stage Remedial Cards"*.
  - **Metacognitive Calibration:** Mandatory pre-answer confidence rating (`0.25 / 0.60 / 0.95`) computes rolling **Brier score** (`(1/N) * sum((p_i - y_i)^2)`) and flags **High-Confidence Misses** (`pre_confidence >= 0.90 && outcome == 0`) for hypercorrection feedback + fast re-test.
  - *Acceptance Criteria:* A 5-question short-answer micro-exam consumes `<= 1` CLI grading turn; every failed rubric criterion links to a verified `SourceAnchor`; high-confidence misses appear in a dedicated *"Blind Spots"* section.

- **`FR-4.5` Advanced Mastery Primitives (`V2`, `P2`)**
  - **Feynman Teach-Back Evaluator** (free-text or local macOS Speech/Whisper dictation graded across Factual Accuracy, Causal Depth, Completeness, Clarity -> 1-click conversion to an Evergreen `feynman_note`).
  - **Faded Worked Examples Ladder** (Worked -> Faded -> Transfer, dynamically gated by Concept Stability `S` to avoid the Expertise Reversal Effect).
  - **FIRe Repetition Compression** (fractional implicit review credit trickled down verified `encompasses` edges), **Orbit-style Inline Mnemonic Reader**, and **On-Device FSRS-6 Weight Optimizer** (unlocked at `>= 400` `ReviewEvent`s).
  - *Acceptance Criteria:* Expertise Reversal gating automatically hides full worked solutions for concepts with `S >= 14 days`; local FSRS-6 optimization runs completely offline without cloud upload.

---

### Epic 5: Local-First Markdown Notes & Pedagogical Knowledge Graph

- **`FR-5.1` Ultra-Fast Native Markdown Note Editor & External Vault Sync (`v0.1`, `P0`)**
  - AppKit TextKit 2 editor backed by clean UTF-8 `.md` files in `notebooks/<slug>/notes/` with YAML frontmatter (`id`, `title`, `type`, `concepts`, `created`, `updated`). Supports live `[[wikilinks]]` autocomplete, backlinks panel, inline citation keys (`[^cite_8f2a]`) rendered as interactive pills (hover = verbatim quote + trust tier + staleness status; click = `<100 ms` source jump; Markdown export remains standard readable footnotes), and optional typed link shorthand (`prereq:: [[Sendable]]`).
  - External edits made in Obsidian/VS Code/Git trigger debounced `FSEvents` (150 ms) reconciliation updating derived `markdown_wikilink` edges and FTS5 index without corrupting `state/knowledge.sqlite` FSRS logs or note UUIDs.
  - *Acceptance Criteria:* Keystroke-to-glass latency `<= 8 ms` on a 100 KB Markdown note; editing a `.md` file externally in VS Code reflects updated backlinks and FTS5 search hits within `<= 500 ms` with `0` lost `StudyItem` or `ReviewEvent` associations.

- **`FR-5.2` Disciplined 4-Node Pedagogical Ontology (`v0.1`, `P0`)**
  - Prevents graph hairballs via strictly bounded node types: **`Concept`** (primary visible layer), **`Note`** (toggleable / ego view), **`Source`** (toggleable / provenance mode), and **`StudyItem`** (**always collapsed inside parent `Concept` badge**—never rendered as hundreds of loose dots).
  - **Typed Directed Edges:**
    - *v0.1 Core (6 types):* `prerequisite_of` (drives DAG), `part_of`, `implements`, `contrasts_with` (drives interleaved practice), `cited_in` / `links_to` (provenance & `[[wikilinks]]`).
    - *V1.5 Addition:* `contradicts` (epistemic conflicts across sources/notes).
    - *V2 Addition:* `encompasses` (weighted `alpha in (0, 1]` for FIRe compression).
  - *Acceptance Criteria:* Adding 500 flashcards to 20 concepts renders exactly 20 `Concept` nodes on the default graph canvas (never 520 dots); every edge enforces schema-validated `edge_type`.

- **`FR-5.3` SwiftUI `Canvas` Prerequisite DAG, Local 2-Hop Ego View & Mastery Heatmap (`v0.1`, `P0`, Binding #6)**
  - Two purpose-built default views (replacing unguided force-directed hairballs):
    1. **Prerequisite DAG View:** Layered topological layout (Sugiyama-style) ordered by `prerequisite_of` edges so weak foundations stand out immediately.
    2. **Local 2-Hop Ego View (Editor/Reader Sidebar):** Active Note/Concept with prerequisites on left, dependents on right, contrasting concepts above, cited sources below.
  - **Deterministic Mastery-Heatmap Encoding:**
    - *Unexplored* (`#64748B` Slate): 0 active items & 0 exams -> CTA: *"Draft Starter Cards"*.
    - *Fragile / Decaying* (`#EF4444` Coral): `R_C < 0.75` or `>= 2` leeches (or V1.5 `T_C < 0.60`) -> CTA: *"Review Weak Cards Now"*.
    - *Consolidating* (`#F59E0B` Amber): `R_C >= 0.75` and `S_C < 14 d` -> CTA: *"Continue Review / Micro-Exam"*.
    - *Mastered* (`#10B981` Emerald): `R_C >= 0.85` and `S_C >= 14 d` (and V1.5 `T_C >= 0.75`).
    - *Stale Upstream Ring* (Pulsing Indigo Halo overlaying any fill): any backing `SourceAnchor` is `stale_pending_review`/`source_removed` -> CTA: *"Inspect Upstream Diff"*.
  - *Acceptance Criteria:* Pan/zoom on a 1,000-node notebook graph sustains `>= 60 FPS` (`120 FPS` target on ProMotion); completing a review immediately updates the parent `Concept` node color within `<50 ms`.

- **`FR-5.4` Human-in-the-Loop Ghost AI Suggestions & Weak-Prerequisite Bottleneck Finder (`V1.5`, `P1`)**
  - User-triggered concept/edge extraction deduplicates candidates against existing concepts (normalized title + aliases + local embedding cosine `>= 0.85`) and stages proposals as dashed **Ghost Suggestions** (`status = suggested`, backed by `evidence_anchor_id`). Dismissed suggestions persist as `status = rejected` tombstones so they never re-spam.
  - **Root-Cause Bottleneck Finder:** Selecting a target goal Concept runs local upstream `prerequisite_of` BFS, dims mastered nodes to 25% opacity, illuminates fragile/unexplored prerequisite bottlenecks, and offers a 1-click *"Build Targeted Remedial Session"*.
  - *Acceptance Criteria:* Rejecting an AI edge suggestion permanently suppresses identical `(from, to, edge_type)` proposals on future extractions; bottleneck BFS highlights the exact transitive prerequisite chain in `<20 ms`.

- **`FR-5.5` Metal GPU Global Graph & Ecosystem Bridges (`V2`, `P2`)**
  - Swap in Metal `MTKView` + GPU Barnes-Hut compute shader behind `GraphRenderer` for 10,000+ node global vault constellations (`60–120 FPS`), add cross-notebook `same_as` concept linking, and Anki `.apkg` / external Obsidian vault bridges.
  - *Acceptance Criteria:* 10,000-node / 30,000-edge graph pans and zooms at `>= 60 FPS` with `<16.6 ms` frame time on base M1/M2 Apple Silicon.

---

### Epic 6: Phone Remote Control (v0.1 Seams -> V1.5 Offline-First PWA -> V2 Native iOS)

- **`FR-6.1` Clean `CoreEngine` Remote API Seam & Offline-Ready Event Log (`v0.1`, `P0`)**
  - Although the Mobile PWA ships in V1.5, v0.1 designs `CoreEngine` with clean actor boundaries, versioned DTO contracts (`/api/v1/*`, `/ws/v1`), and **append-only client-ULID `ReviewEvent` rows** so V1.5 attaches Hummingbird 2 without refactoring storage, FSRS, or retrieval.
  - *Acceptance Criteria:* `CoreEngine` builds and passes unit tests with zero `SwiftUI`/`AppKit` imports; `ReviewEvent` deterministic replay unit tests pass with out-of-order multi-device ULID inputs.

- **`FR-6.2` Embedded Hummingbird 2 Server & Zero-Infra Transport (`V1.5`, `P0`)**
  - Embed **Hummingbird 2 + `HummingbirdWebSocket` (`SwiftNIO`)** inside `CoreEngine` bound strictly to **`127.0.0.1:<port>`** (default `48921`, dynamic fallback).
  - **Transport Hierarchy:** (1) **Tailscale Serve (Primary):** 1-click detection/config providing private tailnet + auto Let's Encrypt HTTPS (`wss://` and iOS Safari Service Workers work natively, zero 100 s idle timeout, \$0 cloud infra); (2) **Cloudflare Named Tunnel (Secondary):** `cloudflared` with mandatory **25 s WebSocket ping/pong heartbeats** (explicitly disallowing ephemeral Quick Tunnels whose changing origins wipe PWA IndexedDB); (3) **LAN HTTP Fallback:** clearly badged *"Local Wi-Fi • Online Only"*.
  - *Acceptance Criteria:* Server binds exclusively to loopback (`127.0.0.1`) under Tailscale/Cloudflare modes; Cloudflare WebSocket streams stay connected continuously past 5 minutes via 25 s heartbeats.

- **`FR-6.3` Zero-Log QR Pairing, Scoped Tokens & High-Privilege Guardrails (`V1.5`, `P0`)**
  - *"Pair Mobile Device"* generates a single-use **256-bit CSPRNG code** (120 s TTL, rate-limited max 5 failed attempts/min -> auto-expire) encoded in the **URL fragment (`#`)**: `https://<host>/pair#code=<base64url>&v=1` (never transmitted in HTTP paths or proxy logs). PWA extracts `location.hash`, strips via `history.replaceState`, and `POST`s over TLS to `/api/v1/auth/pair`.
  - Server issues: (a) `HttpOnly; Secure; SameSite=Strict` session cookie for PWA/WS, and (b) a **scoped ingest-only Bearer token** exclusively for `/api/v1/inbox` (cannot invoke LLMs or read notes). Device token hashes live in macOS Keychain with per-device 1-click **Revoke** and a menu-bar **Global Kill Switch**. WebSocket upgrades enforce strict `Origin`/`Host` allowlists (anti-CSWSH). Remote endpoints are permanently restricted to Mode A registered notebooks.
  - *Acceptance Criteria:* Pairing code never appears in server access logs or reverse-proxy URL logs; revoking a device invalidates active WebSockets within `<1 s`; using the ingest token against `/api/v1/runs` returns HTTP `403`.

- **`FR-6.4` Server-Buffered `seq`-Resumable WebSocket Streaming (`V1.5`, `P0`)**
  - `POST /api/v1/runs` returns `{ run_id }` immediately and streams monotonic `seq`-numbered events (`retrieval_citations` in ~15 ms, `token_delta`, `done`, `error`) from a server ring buffer. When iOS Safari suspends the socket on app switch/screen lock and reconnects with `{ subscribe: run_id, after_seq: N }`, the server replays all missed deltas seamlessly.
  - *Acceptance Criteria:* Locking an iPhone for 30 seconds mid-stream and unlocking replays 100% of missed tokens with zero duplicates or dropped citations.

- **`FR-6.5` Offline-First Mobile PWA & Mac-Asleep Resilience (`V1.5`, `P0`, Binding #6)**
  - While online, the PWA caches a compact **IndexedDB offline bundle** (~5–20 MB): today + next 3 days' FSRS due flashcards, recent/starred notes, and cached micro-quizzes. When `/ping` times out (2 s, Mac asleep), the PWA flips cleanly into **"Mac Asleep — Offline Study Mode"** (disabling live LLM Q&A while keeping flashcard reviews, quick notes, and URL capture 100% usable).
  - **Conflict-Free Reconciliation + Multi-Device Same-Session Dedupe Guard:** Offline reviews append immutable client-ULID `ReviewEvent` rows to an IndexedDB outbox. On reconnect, macOS ingests unseen ULIDs idempotently, sorts by `(reviewed_at, id)`, applies a **multi-device same-session deduplication guard** (detecting overlapping reviews of the same `study_item_id` from distinct `device_id`s within `<4 hours` so clock skew or duplicate study applies FSRS-6 same-day logic rather than double-multiplying stability), and deterministically replays `swift-fsrs`.
  - **iOS Storage Persistence Guard:** On first iOS open, display an onboarding banner guiding *"Add to Home Screen"* (standalone mode resists Safari's 7-day script-storage eviction), request `navigator.storage.persist()`, and display a warning pill if unsynced outbox events exceed 48 hours.
  - **Optional Desk Wake Lock:** Default-OFF macOS setting *"Keep Mac Reachable While Plugged In"* acquires `IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep)` **strictly on AC power**, releasing immediately upon unplugging.
  - *Acceptance Criteria:* Reviewing 30 cards offline on iPhone + 5 overlapping cards on Mac reconciles on reconnect with `0` lost events, `0` stability double-counting, and identical due dates across both devices; unplugging MacBook power releases the `IOPMAssertion` within `<2 s`.

- **`FR-6.6` Mobile Share Sheet / Quick URL Capture (`V1.5`, `P1`)**
  - Provide a 1-click downloadable **Apple Shortcut** (solving iOS Safari's lack of `web_share_target`) using the scoped ingest-only token to `POST` `{ url, title, note, target_notebook }` to `/api/v1/inbox` (falling back to opening PWA `/capture?url=...` -> IndexedDB offline outbox if Mac is asleep). Android PWA uses standard `manifest.webmanifest` `share_target`. All captured URLs land in `CrawlCandidate` (`pending_triage`) and never auto-invoke coding CLIs.
  - *Acceptance Criteria:* Sharing a URL from iOS Safari lands in the target notebook's `CrawlCandidate` Triage Inbox when Mac is awake (or syncs automatically on next Mac wake) with `0` automatic CLI invocations.

- **`FR-6.7` Thin Native iOS Companion App & Optional E2EE Relay (`V2`, `P2`)**
  - Native SwiftUI iOS client over the identical `/api/v1/*` + `/ws/v1` API adding native Share Extension, local offline study reminders + APNs, Bonjour mDNS LAN discovery with pinned TLS, and native `GRDB` offline storage, plus an optional Zero-Knowledge E2EE WebSocket Relay (X25519 + Noise) for non-Tailscale users.
  - *Acceptance Criteria:* iOS app shares the exact `swift-fsrs` and API DTO packages with macOS; E2EE relay server never holds vault decryption keys.

---

## 6. Unified Domain Data Model

### 6.1 Entity-Relationship Diagram

```mermaid
erDiagram
    Notebook ||--o{ Source : contains
    Notebook ||--o{ Note : contains
    Notebook ||--o{ Concept : scopes
    Notebook ||--o{ CrawlJob : executes
    Notebook ||--o{ ExamSession : hosts
    Notebook ||--o{ LLMRun : logs

    Source ||--o{ SourceSnapshot : versions
    Source ||--o| WatchPolicy : monitored_by
    SourceSnapshot ||--o{ SourceChunk : chunked_into
    SourceSnapshot ||--o{ SourceAnchor : anchors_spans

    CrawlJob ||--o{ CrawlCandidate : stages

    Concept ||--o{ StudyItem : tested_by
    StudyItem ||--o{ ReviewEvent : logs_fsrs
    StudyItem }o--o{ SourceAnchor : grounded_in
    Note }o--o{ SourceAnchor : cites

    Concept ||--o{ GraphEdge : connects
    Note ||--o{ GraphEdge : connects
    Source ||--o{ GraphEdge : connects

    ExamSession ||--o{ ExamAttempt : records
    ExamAttempt }o--|| StudyItem : evaluates
```

### 6.2 Entity-to-Physical-Store Ownership Matrix (Binding Reconciliation #1)

| Entity | Physical Store | Key Columns / Fields | Durability & Rebuild / Sync Behavior |
| :--- | :--- | :--- | :--- |
| **`Notebook`** | `state/knowledge.sqlite` + `notebook.toml` | `id` (ULID), `slug`, `title`, `vault_rel_path`, `default_target_retention` (`0.90`), `daily_new_card_limit` (`15`), `strict_grounding_mode` (`pinned_only \| all_sources \| augmented`) | Canonical in `state/knowledge.sqlite`; config mirrored to `notebook.toml`. (Derived centroid vectors live exclusively in `.cache/search-index.sqlite`.) |
| **`Source`** | `state/knowledge.sqlite` | `id`, `notebook_id`, `canonical_url`, `title`, `source_type` (`llms_txt \| git_repo \| sitemap_doc \| web_article \| pdf \| local_md`), `trust_tier` (`pinned_authoritative \| supplemental_reading`), `version_mode` (`rolling_latest \| version_pinned`), `pinned_ref`, `current_snapshot_id`, `etag`, `last_modified`, `status` (`active \| unreachable \| needs_manual_capture \| archived`) | Canonical in `state/knowledge.sqlite`. |
| **`WatchPolicy`** | `state/knowledge.sqlite` | `id`, `source_id`, `enabled`, `cadence` (`manual \| daily \| weekly \| on_release`), `last_pinged_at`, `last_changed_at`, `auto_promote_child_pages` (default `false`), `consecutive_errors` | Canonical in `state/knowledge.sqlite`. |
| **`SourceSnapshot`** | Metadata: `state/knowledge.sqlite`; Text: `sources/*.md` + raw `.pdf` | `id`, `source_id`, `version_seq`, `content_sha256`, `section_hashes_json`, `markdown_rel_path`, `raw_artifact_rel_path`, `diff_summary_json`, `fetched_at` | **Immutable.** Old snapshots retained on disk while any `SourceAnchor` referencing them is `stale_pending_review` or `source_removed`. |
| **`SourceChunk`** | **`.cache/search-index.sqlite`** *(Disposable)* | `id`, `snapshot_id`, `notebook_id`, `heading_path`, `chunk_index`, `char_start`, `char_end`, `text`, `text_sha256`, `token_count` (`<= 400`), `fts5_rowid`, `vec_int8_blob`, `embedding_model_id` | **Truly disposable.** Deterministically rebuilt from `sources/*.md` + `notes/*.md`. |
| **`NotebookCentroidCache` & `ConceptEmbeddingCache`** | **`.cache/search-index.sqlite`** *(Disposable)* | `NotebookCentroidCache(notebook_id, embedding_model_id, centroid_vec_blob, updated_at)`; `ConceptEmbeddingCache(concept_id, embedding_model_id, vec_int8_blob)` | **Truly disposable.** Keyed by `embedding_model_id` so upgrading from CoreML `bge-small` (384-d) to MLX `nomic-embed` (512-d) never causes vector dimension mismatches or pollutes `state/knowledge.sqlite`. |
| **`SourceAnchor`** | `state/knowledge.sqlite` | `id`, `source_id`, `snapshot_id`, `heading_path`, `quote_exact`, `quote_prefix`, `quote_suffix`, `char_start`, `char_end`, `page_number`, `anchor_status` (`intact \| minor_edit \| stale_pending_review \| source_removed`), `last_similarity`, `previous_quote_exact` | Canonical durable W3C `TextQuoteSelector` bridge; survives chunk re-indexing. |
| **`CrawlJob` & `CrawlCandidate`** | Metadata: `state/knowledge.sqlite`; Preview MD: `.cache/temp/` | `CrawlJob`: `mode`, `max_depth`, `max_pages`, `domain_rules_json`, `relevance_threshold`, `status`. `CrawlCandidate`: `canonical_url`, `simhash_64`, `relevance_score`, `matched_concept_ids_json`, `triage_status` (`pending_triage \| promoted_supplemental \| promoted_pinned \| saved_later \| dismissed \| domain_muted`) | Quarantine table invisible to RAG/FSRS. Dismissed/muted tombstones persist in `state/knowledge.sqlite`. |
| **`Note` & `NoteAnchor`** | Prose: **`notes/*.md`** *(Canonical)*; Metadata/Links: `state/knowledge.sqlite` | `id` (YAML frontmatter ULID), `notebook_id`, `file_rel_path`, `title`, `note_type` (`literature \| concept \| synthesis \| feynman`), `body_sha256`, `staleness_status`; `NoteAnchor(note_id, anchor_id, citation_key)` | `.md` file is canonical for prose & `[[wikilinks]]`; `FSEvents` keeps metadata, `NoteAnchor`, and `.cache` FTS5 synced. |
| **`Concept`** | `state/knowledge.sqlite` | `id`, `notebook_id`, `slug`, `canonical_name`, `aliases_json`, `summary`, `primary_note_id`, `status` (`verified \| ai_suggested \| rejected`), `cached_retrievability`, `cached_median_stability`, `cached_transfer_score`, `cached_mastery_state`, `has_stale_anchors`, `has_calibration_warning` | Canonical in `state/knowledge.sqlite`; materialized rollups updated synchronously on every `ReviewEvent`. |
| **`GraphEdge`** | `state/knowledge.sqlite` (parsed `links_to` derived from `.md`) | `id`, `notebook_id`, `from_node_type`, `from_node_id`, `to_node_type`, `to_node_id`, `edge_type`, `weight`, `provenance` (`user \| markdown_wikilink \| ai_suggested`), `status` (`verified \| suggested \| rejected`), `confidence`, `evidence_anchor_id`, `rationale` | `markdown_wikilink` edges rebuilt from `.md`; curated edges and `rejected` tombstones are canonical in `state/knowledge.sqlite`. |
| **`StudyItem`** | `state/knowledge.sqlite` + `state/backups/` JSONL | `id`, `notebook_id`, `item_type`, `bloom_level`, `enrollment_status` (`staged_candidate \| active \| suspended \| leech \| archived`), `staleness_status`, `prompt_md`, `answer_md`, `rubric_json`, `quality_lint_score`, `sibling_group_id`, plus embedded FSRS-6 fields (`state`, `difficulty`, `stability`, `due_at`, `last_review_at`, `reps`, `lapses`) | Canonical in `state/knowledge.sqlite`; joined via `StudyItemConcept` & `StudyItemAnchor`. |
| **`ReviewEvent`** | `state/knowledge.sqlite` + `state/backups/` append-only JSONL | `id` (client ULID), `study_item_id`, `reviewed_at`, `device_id`, `review_origin`, `rating` (`1..4`), `pre_confidence`, `outcome_binary`, `brier_error`, `is_hypercorrection_event`, `duration_ms`, `fsrs_stability_before/after`, `credit_fraction` | **Append-only immutable log.** Enables conflict-free V1.5 offline PWA replay with multi-device same-session dedupe guard. |
| **`ExamSession` & `ExamAttempt`** *(V1.5)* | `state/knowledge.sqlite` | `ExamSession`: `exam_mode`, `scope_concept_ids_json`, `status`, `overall_score`, `session_brier_score`. `ExamAttempt`: `study_item_id`, `user_response_md`, `pre_confidence`, `rubric_evaluation_json`, `score` | Canonical in `state/knowledge.sqlite`. |
| **`LLMRun` & `PromptCache`** | `state/knowledge.sqlite` | `LLMRun`: `run_id`, `notebook_id`, `provider_kind`, `model_id`, `status`, `last_seq`, `usage_json` (supports V1.5 `seq`-resumable WS). `PromptCache`: `(content_sha256, template_ver, schema_ver, result_json)` | Enables resumable streaming, turn-cost telemetry, and zero redundant re-generation. |

---

## 7. Non-Functional Requirements (Performance, Offline, Security & Threat Model)

### 7.1 Performance & Resource SLOs (Reference Hardware: Base Apple Silicon M1/M2, 16 GB RAM)

| Metric | Target (p50 / p95) | Verification Method |
| :--- | :--- | :--- |
| Cold Launch to Interactive UI | `< 200 ms / < 350 ms` | XCTest signposts (`os_signpost`) on clean boot with 10k-chunk vault |
| Warm Activation (Menu Bar -> Window) | `< 40 ms / < 80 ms` | UI signpost from `.accessory` to first keyframe |
| Hybrid Search (`FTS5` + `sqlite-vec` RRF, 100k chunks) | `< 8 ms / < 15 ms` | Automated benchmark suite over synthetic 100k-chunk SQLite DB |
| Local Pre-Answer Grounding Rail | `< 20 ms / < 30 ms` | Submit-to-rail render signpost before CLI dispatch |
| Note Open (100 KB Markdown) / Keystroke-to-Glass | `< 16 ms / < 30 ms` · `< 8 ms` | Instruments Time Profiler & Core Animation frame timing |
| Inline Citation Jump-to-Highlight (MD & PDF) | `< 50 ms / < 100 ms` | Click-to-scroll+highlight instrumentation |
| Flashcard Flip & FSRS-6 Commit / Dashboard Load | `< 5 ms / < 10 ms` · `< 20 ms` | Offline benchmark with 5,000 `ReviewEvent` rows |
| Graph Pan/Zoom (1,000 nodes Canvas / 10k V2 Metal) | `120 FPS` / `60–120 FPS` | Metal / Core Animation GPU frame capture (`<8.3 ms` / `<16.6 ms`) |
| Warm CLI Dispatch / Streaming TTFT | `< 50 ms` / `400–1200 ms` | `CLIProcessRunner` timestamp delta to first `.textDelta` |
| Deep Idle RSS / Active Q&A RSS / Peak Standard RSS | `<= 80 MB` / `<= 1.0 GB` / `<= 1.5 GB` | `vmmap` / Instruments Allocations on 16 GB MacBook Air |

### 7.2 Security & Threat Model

| Threat Vector | Severity | Concrete Architectural Mitigation |
| :--- | :---: | :--- |
| **Indirect Prompt Injection -> Local RCE / Secret Exfiltration via Coding CLI** | **P0** | Mode A (`closedWorldNoTools`) mandatory in v0.1: empty `0555` `cwd` outside vault/`$HOME`; `claude --safe-mode --tools "" --strict-mcp-config`; `agy acp --stdio --sandbox` with Swift host auto-denying 100% of tool requests; strict `<source_chunks>` data delimiters; `CrawlCandidate` quarantine blocks unvetted pages from reaching CLIs. |
| **Catastrophic Loss of Study / Citation History on Re-Index** | **P0** | Physical two-DB split (`state/knowledge.sqlite` canonical + append-only JSONL backups vs. `.cache/search-index.sqlite` disposable); old `SourceSnapshot` retention while stale anchors exist. |
| **Vendor ToS Violation / Account Ban (OAuth Scraping or Bot Polling)** | **P0** | Hard prohibition on reading/proxying OAuth credentials; unmodified official local binaries only; zero unattended background CLI calls; co-equal `DirectAPIAdapter` (BYOK) from Day 1. |
| **V1.5 Remote Phone Hijack / Proxy Token Leakage / CSWSH** | **P0** | Hummingbird bound strictly to `127.0.0.1`; single-use 256-bit QR token passed only in URL `#fragment` (zero proxy logs); rate-limited `/auth/pair`; Keychain device hashes + 1-click revoke + menu-bar Kill Switch; scoped ingest-only Shortcut token; strict `Origin`/`Host` WebSocket checks; remote permanently locked to Mode A registered notebooks. |
| **Orphaned CLI / `WKWebView` Memory & CPU Exhaustion** | **P1** | `setpgid` process-group kill cascade + `willTerminate` cleanup; 4-state RAM lifecycle with 400 MB worker RSS watchdog, ephemeral max-2 `WKWebView` teardown, and `DispatchSource.makeMemoryPressureSource` shedding. |
| **Dual-Store Split-Brain (External Editor / Multi-Device Offline Sync)** | **P1** | Single authority per datum (`.md` owns prose/wikilinks via 150 ms debounced `FSEvents` + SHA-256 self-write guard; `state/knowledge.sqlite` owns study/anchor state); ULID append-only `ReviewEvent` replay + `<4 h` multi-device same-session dedupe guard. |
| **Anti-Bot / CAPTCHA / Crawl Legal Compliance** | **P1** | Strict `robots.txt` + `<= 1 req/sec/host` politeness; hard stop on HTTP 403/429 or Turnstile/CAPTCHA with `needs_manual_capture` user fallback (zero bypass attempts). |

---

## 8. Phased Roadmap, Sprint 0 Spikes, Risks & Success Metrics

### 8.1 Phased Roadmap & Release Exit Gates

| Release | Core Scope Delivered | Mandatory Ship Exit Gate |
| :--- | :--- | :--- |
| **Sprint 0 (Weeks 1–2): Validation Spikes** | Complete Spikes `S0-1` through `S0-5` (below) before writing feature UI. | All 5 spikes pass numeric latency, security lockdown, and build feasibility gates. |
| **v0.1 MVP (Weeks 3–12): Lean Native Mac Core** | Native Swift 6 + TextKit 2 + `PDFView` macOS 15+ Apple Silicon app; Developer ID Notarized + Homebrew Cask + Sparkle 2; `SMAppService.mainApp` menu bar (`<= 80 MB` deep idle); Two-DB SQLite split + Canonical Markdown vault + bundled CoreML `bge-small-en-v1.5` INT8; Mode A Grounded Q&A (`<30 ms` rail, `<100 ms` citations); `ClaudeCodeAdapter` + `AntigravityAdapter` (`agy acp --sandbox`) + `DirectAPIAdapter`; Unified Pin+Ping Docs (`llms.txt`, GitHub `/docs`, Tier 0–2 + PDF/Vision, `ETag`/section SHA-256 + W3C fuzzy re-anchoring + side-by-side stale diff + soft FSRS reset); Bounded Tier 0–2 Auto-Crawl -> Reading Triage Inbox; Citation-Grounded Flashcards (Card Staging Queue + Matuschak linter + `swift-fsrs` FSRS-6 interleaved daily review + Mastery Summary); Notes + SwiftUI `Canvas` Prerequisite DAG & 2-Hop Ego View w/ Mastery Heatmap; clean `CoreEngine` `/api/v1` + ULID `ReviewEvent` seams. | Pass 25-prompt grounding/refusal eval (`>= 95%`), 0 P0 prompt-injection or data-loss defects, all Section 7.1 p95 latency/RAM budgets verified on a 16 GB MacBook Air, and clean notarized install on fresh Sequoia Mac. |
| **V1.5 Fast Follow (+6–8 Weeks): Phone Remote + Deep Mastery** | Embedded Hummingbird 2 (`127.0.0.1`) + Tailscale Serve / CF Named Tunnel + Zero-Log `#fragment` QR Pairing + **Offline-First Mobile PWA** (IndexedDB due cards + ULID outbox + same-session dedupe guard + `seq`-resumable WS + Home-Screen persistence guard + AC-only `IOPMAssertion`) + **1-Tap Apple Shortcut**; **Adaptive Micro-Exams + 3-Min Pre-Tests + Batched Rubric Grading + Brier/Hypercorrection Dashboard**; `CodexAdapter` (`app-server` + `exec --output-schema`) + `ACPGenericAdapter` (`gemini`, `opencode`) + `LocalMLXAdapter` (`Qwen3` / macOS 26 `FoundationModels`) + optional MLX `nomic-embed` upgrade; **Mode B** opt-in read-only local repo Deep Research; Ephemeral max-2 `WKWebView` SPA crawler + Depth-2 Exploratory crawl + `contradicts` alerts; **Ghost AI Graph Suggestions** + **Weak-Prerequisite Bottleneck Finder**; `NSBackgroundActivityScheduler` digests. | Offline iPhone review + Mac wake sync passes 100% chaos tests (screen lock mid-stream, 72 h offline, overlapping multi-device reviews); `WKWebView` teardown returns helper RAM to 0 MB; 5-question exam grades in 1 CLI turn. |
| **V2 Expansion: Native Ecosystem & Scale** | **Thin Native iOS Companion App** (native Share Extension, APNs/local reminders, Bonjour LAN + pinned TLS, native GRDB) + optional **Zero-Knowledge E2EE Cloud Relay**; **Metal `MTKView` + GPU Barnes-Hut** global vault graph (10k+ nodes); **Feynman Voice/Text Teach-Back Evaluator**; **Faded Worked Examples Ladder** (Expertise Reversal); **FIRe `encompasses`** repetition compression + Orbit Mnemonic Reader + on-device FSRS-6 weight optimizer (`>= 400` reviews); `SMAppService.agent` LaunchAgent extraction; cross-notebook `same_as` concept registry + Anki `.apkg` / external Obsidian interop. | 10k-node Metal graph holds `>= 60 FPS`; E2EE relay passes independent crypto audit; native iOS companion passes App Store Review. |

### 8.2 Sprint 0 Technical Validation Spikes (Mandatory De-Risking)
1. **`S0-1` (`agy` Runtime Tool-Lockdown Proof):** Empirically verify (a) `agy acp --stdio --sandbox` programmatically intercepts and rejects all tool/fs/terminal requests from adversarial prompt-injection payloads, AND (b) whether `agy -p --json-schema --sandbox --mode plan` hard-disables tools at runtime. *Fallback if `agy -p` permits any tool:* Route all untrusted structured extractions on `agy` exclusively through `agy acp` + Swift strict JSON repair, or restrict untrusted crawled sources to `claude`/`DirectAPIAdapter`.
2. **`S0-2` (`GRDB` + Statically Linked `sqlite-vec` Swift 6 Build):** Compile custom SQLite amalgamation + `sqlite-vec` (NEON SIMD) inside Swift 6 SPM with GRDB `DatabasePool` WAL; verify `<15 ms` p95 hybrid FTS5 + `int8` KNN + RRF query over 100k synthetic chunks.
3. **`S0-3` (CoreML `bge-small-en-v1.5` INT8 ANE Benchmark):** Verify app bundle delta (`<= 65 MB`), `<150 MB` resident RAM, ANE throughput on bulk doc ingestion, and Recall@10 quality on real `llms.txt` / RFC technical corpora (`<= 400`-token chunking).
4. **`S0-4` (`claude --safe-mode --tools ""` Warm Pool & Strict Schema Proof):** Benchmark cold vs. warm `stream-json` dispatch latency, verify `prompt_cache` hits across follow-up notebook turns, test `--json-schema` reliability across our OpenAI-strict schemas, and verify zero orphaned processes under `setpgid` kill tests.
5. **`S0-5` (TextKit 2 Citation Pills & `FSEvents` Round-Trip Proof):** Prototype 100 KB Markdown editing (`<= 8 ms` keystroke) with inline interactive citation chips and verify external VS Code/Obsidian edits preserve YAML `id:` and `NoteAnchor` bindings cleanly.

### 8.3 Key Risks & Mitigations

| Risk | Likelihood / Impact | Concrete Mitigation |
| :--- | :---: | :--- |
| **Coding CLI Flags or Protocols Break on Upstream Updates** | High / High | Version-gated capability detection in `healthCheck()`, golden fixture contract tests against CLI stdout/JSON-RPC, clean `ProviderError` upgrade guidance, and co-equal `DirectAPIAdapter` fallback. |
| **Consumer Subscription Quota Exhaustion (`429` / 5h Window)** | High / High | Zero unattended background CLI calls, upfront turn-cost previews, content-hash memoization, fast-tier defaults (`sonnet --effort low`, `gemini-3.8-flash-low`), 1-click provider failover pill. |
| **Upstream Doc Site Markup Drift Causes Noisy Diffs** | Medium / Medium | Prefer Tier 0/1 (`llms.txt`, GitHub raw `.md`, sitemaps) first; strip volatile timestamps/hashes before section SHA-256; W3C 3-tier fuzzy re-anchoring suppresses cosmetic moves (`sim == 1.0`). |
| **AI Flashcard Overload Triggers User Churn ("Anki Death Spiral")** | Medium / High | Mandatory Card Staging Queue, Matuschak quality linter, semantic duplicate filter (`>= 0.88`), daily new-card cap (15), target retention workload estimator, automatic leech flagging (`>= 4` lapses). |
| **V1.5 iOS Safari PWA Storage Eviction or Socket Drops** | Medium / High | Standalone Home-Screen install onboarding + `navigator.storage.persist()` + >48 h unsynced warning; server-buffered `seq`-resumable WebSockets + 25 s heartbeats; native iOS path in V2. |

### 8.4 Success & Guardrail Metrics

| Category | Metric | Target (v0.1 / V1.5) |
| :--- | :--- | :--- |
| **North Star (Learning Efficacy)** | **30-Day Durable Concept Mastery Rate:** % of active user concepts reaching *Mastered* (`R >= 0.85`, `S >= 14 d`) with zero unresolved stale anchors | `>= 35%` of studied concepts within 30 days |
| **Trust & Grounding (NotebookLM Parity)** | **Citation Click-Through & Verification Accuracy:** % of Q&A sessions with `>= 1` citation click; % of clicked citations highlighting exact supporting span | `>= 40%` session click-through; `>= 98%` accurate highlight |
| **Living Docs Utility** | **Stale-Doc Resolution Rate:** % of `stale_pending_review` cards/notes resolved (updated or confirmed) within 7 days of upstream change | `>= 60%` resolved within 7 days; `< 5%` false-positive alert rate |
| **Anti-Burnout Guardrail** | **Card Staging Acceptance & Daily Overdue Ratio:** % of AI-staged cards accepted by users; % of active reviewers with overdue backlog `> 3x` daily cap | `>= 50%` staging acceptance; `< 10%` users in backlog spiral |
| **Anti-Slop Crawl Guardrail** | **Triage Promotion Signal Rate:** % of surfaced `CrawlCandidate`s promoted vs. muted/dismissed; `0` unvetted candidates leaking to RAG | `>= 30%` promotion rate; **`0` RAG leaks** |
| **Speed & Reliability Guardrails** | Local p95 search (`<= 15 ms`), deep idle RAM (`<= 80 MB`), crash-free sessions (`>= 99.5%`), CLI unintended tool-call attempts (`0` allowed in Mode A) | `100%` Mode A tool-block enforcement; `>= 99.5%` crash-free |
