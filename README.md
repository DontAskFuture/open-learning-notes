# `open-learning-notes`

A **local-first, ultra-fast native macOS NotebookLM alternative** engineered in **Swift 6** for deep concept mastery — powered by Bring-Your-Own (BYO) coding CLI subscriptions (`claude`, `agy`) and BYOK Direct APIs, with living documentation watchers ("Ping Documentation"), guarded auto-crawl triage, native FSRS-6 spaced repetition, and a Prerequisite Mastery DAG knowledge graph.

See [docs/PRD.md](docs/PRD.md) for the complete verified Product Requirements Document.

## Architecture & Module Layout

`open-learning-notes` builds with **zero external SPM dependencies** on **macOS 15+ Apple Silicon (`arm64`)** using Apple Swift 6.1+ Command Line Tools (`swift build` / `swift test` — no `xcodebuild` required):

| Module | Dependencies | Responsibility |
| :--- | :--- | :--- |
| **`CoreModels`** | None (Foundation) | Monotonic Crockford Base32 `ULID`, all domain entities, `SourceSectionsChanged` events, `LLMProviderAdapter` contract, OpenAI-strict JSON Schema definitions & validator, inter-module service protocols, and `/api/v1` + `/ws/v1` DTOs. Zero UI or SQLite dependencies. |
| **`StorageEngine`** | `CoreModels`, system `SQLite3` (WAL + `FTS5`), `Accelerate` (`vDSP`) | Two-DB storage split: canonical `state/knowledge.sqlite` (+ append-only JSONL backups) vs. disposable `.cache/search-index.sqlite` (`FTS5` BM25 + ARM64 `vDSP` SIMD cosine RRF), local CoreML/NaturalLanguage embeddings, and canonical Markdown vault sync (`FSEvents`). |
| **`LLMBackends`** | `CoreModels` | Hardened `CLIProcessRunner` (`setpgid`, empty `0555` cwd, login-shell `PATH`), Mode A zero-tool `ClaudeCodeAdapter`, `AntigravityAdapter` (`agy acp --stdio --sandbox` with host auto-deny), `DirectAPIAdapter`, warm worker pool, and Dual-Lane Concurrency Governor. |
| **`IngestionEngine`** | `CoreModels`, `PDFKit`, `Vision`, `JavaScriptCore` | Deterministic 5-tier extraction waterfall (Tier 0 `llms.txt`/`.md`, Tier 1 `sitemap.xml`/RSS/GitHub `/docs`, Tier 2 HTML readability->Markdown, Tier 4 `PDFKit` + Vision OCR), conditional HTTP `ETag`/section SHA-256 Ping watcher, and bounded `robots.txt`/SimHash crawl engine. |
| **`StudyGraphEngine`** | `CoreModels`, `Accelerate` | Pure Swift 6 FSRS-6 DSR scheduler (21 weights, soft reset, multi-device `<4h` same-session dedupe replay), W3C `TextQuoteSelector` 3-tier fuzzy re-anchoring, Matuschak card linter, interleaved review queue, mastery rollups, and Sugiyama Prerequisite DAG + 2-Hop Ego layout & bottleneck BFS. |
| **`CoreEngine`** | All 5 libraries above | Headless orchestration facade (`CoreEngineAPIProtocol`) with **zero `SwiftUI`/`AppKit` imports**: closed-world Q&A grounding rail + `[C#]` citation verifier, Pin+Ping propagation, Triage promotion, and `/api/v1` + `/ws/v1` remote seam. |
| **`OpenLearningNotesApp`** | `CoreEngine` + macOS UI | Native macOS 15 SwiftUI + AppKit (`TextKit 2`, `PDFView`, SwiftUI `Canvas` graph, `MenuBarExtra` `.accessory` deep-idle lifecycle). |

## Quick Start

```bash
# Build all libraries and the macOS app executable
swift build

# Run the full Swift Testing suite
swift test
```

## Key Architectural Choices

1. **Zero-Dependency Native macOS 15 Stack:** Uses macOS system `libsqlite3` (compiled with `ENABLE_FTS5`, `THREADSAFE=2`, WAL mode) + Apple Silicon `Accelerate`/`vDSP` SIMD vector scoring + pure Swift 6 FSRS-6 math. Compiles deterministically offline in seconds with sub-5 ms hybrid RRF search over 20k+ chunks.
2. **Two-Database Storage Contract:** Canonical study/anchor/graph state lives in `state/knowledge.sqlite` (never wiped, backed up via JSONL); derived chunks, `FTS5`, and embeddings live in disposable `.cache/search-index.sqlite`; user notes and source snapshots remain clean UTF-8 Markdown on disk.
3. **Mode A Zero-Tool Prompt-Injection Isolation:** Untrusted sources run strictly with zero tools inside an empty `0555` working directory enforced at the CLI/ACP runtime layer.
4. **Swift Testing (`import Testing`):** All test targets use Swift 6's built-in `Testing` framework so `swift test` runs out of the box with Command Line Tools alone.
