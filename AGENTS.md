# AGENTS.md — Rillport (macOS Download Manager)

Rillport is a native macOS download manager (IDM-style multi-connection accelerator, queue scheduler, pause/resume engine) built with Swift and SwiftUI (`MACOSX_DEPLOYMENT_TARGET = 26.5`, `SWIFT_APPROACHABLE_CONCURRENCY = YES`).

## Communication & Clarification

- **Response Language:** Respond to the user in Indonesian (using standard English technical terms such as `actor`, `Sendable`, `Range` request, `ViewModel`, etc.). Keep responses concise and direct.
- **Clarify Before Assuming:** Do not guess when requirements are ambiguous, multiple valid approaches exist, or changes affect architecture, storage/manifest format, public APIs, or introduce breaking changes.
- **Push Back When Needed:** If a requested approach conflicts with `docs/`, degrades maintainability, or duplicates existing implementations, push back with technical reasoning and propose an alternative while respecting the user's final decision.
- **No Unsolicited Git Commit/Push:** Never run `git commit` or `git push` unless explicitly instructed by the user.

## Default Workflow Triggers

- **New feature / unclear idea:** Start with `grill-me` (or `grill-with-docs`) before writing code or specs.
- **New planned feature (beyond existing `F00X`):** Add a new `F0XX` entry (`"passes": false`) to `feature_list.json` before implementing, then update `"passes": true` + `evidence` and append to `progress.md` when verified.
- **`kerjakan F00X`:** Run `tdd` + domain skill (`swift-concurrency` / `swiftui-expert-skill` + `no-ai-design-slop`) → verify build & tests → `code-review` → update `feature_list.json` & `progress.md`.
- **Ad-hoc task (bugfix, security, packaging, refactor, significant docs):** Append a concise entry to `progress.md` before finishing; `.agents/hooks/progress-guard.sh` (`Stop` hook) enforces this whenever code/extension/script files change.

## Startup Rules (Every Session)

1. **Read this file first.** Keep context lean; follow progressive disclosure into `docs/`.
2. **Query Graphify before grepping:** If `graphify-out/graph.json` exists, orient yourself with `graphify query` / `graphify explain` / `graphify path` before reading or grepping multiple source files.
3. **Check harness state:** Read `feature_list.json` (open features) and `progress.md` (latest handoff notes).
4. **Verify baseline:** Run `bash scripts/init.sh` (or use `xcode` MCP `BuildProject` / `RunAllTests`) before making changes when starting a feature or debugging.

## graphify

This project uses a local knowledge graph at `graphify-out/` (gitignored; rebuilt automatically on `git commit` via `graphify hook install`).

- For architecture, dependency, or codebase questions when `graphify-out/graph.json` exists, run `graphify query "<question>"`, `graphify explain "<concept>"`, or `graphify path "<A>" "<B>"` first instead of broad grep/file scans.
- Read `graphify-out/GRAPH_REPORT.md` only for high-level architecture overviews when targeted queries are insufficient.
- After modifying `.swift` files during a multi-step session (before committing), run `graphify update .` (AST-only, zero LLM token cost) if you need updated graph queries immediately.
- If `graphify-out/graph.json` is missing (e.g., fresh clone), bootstrap it once with `graphify update .` or `/graphify .`.

## Docs Hierarchy (Progressive Disclosure)

Read only the doc relevant to your current task:

- [docs/PRODUCT.md](docs/PRODUCT.md) — Product scope, core IDM-like features, non-goals.
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — Target module boundaries, Swift Concurrency model, multi-segment engine lifecycle.
- [docs/DESIGN.md](docs/DESIGN.md) — Native macOS SwiftUI design system & anti-AI-slop rules.
- [docs/RELIABILITY.md](docs/RELIABILITY.md) — `os.Logger` observability, crash-safe resume persistence, offline mock HTTP test harness.

## Installed Project Skills (`.agents/skills/`)

Load the narrowest matching skill before executing:

- **Planning & Specs:** `grill-me`, `grill-with-docs`, `to-spec`, `domain-modeling`
- **Swift & Concurrency:** `swiftui-expert-skill`, `swift-concurrency`
- **UI & Anti-AI-Slop:** `swiftui-design-skill`, `no-ai-design-slop`, `audit-ai-design-slop`, `swiftui-liquid-glass`
- **Engineering Workflow:** `tdd`, `code-review`, `improve-codebase-architecture`, `diagnosing-bugs`, `handoff`, `writing-for-agents`
- **Discovery & Graph:** `find-skills`, `graphify`

## Architecture & Concurrency Boundaries

- **UI Layer (`Rillport/App/`, `Rillport/Features/`):** SwiftUI views and `@MainActor` `@Observable` view models only. No direct `URLSession` sockets or raw `FileHandle` I/O inside views.
- **Core Engine (`Rillport/Core/`):** Pure Swift actors/services (`DownloadCoordinator`, `SegmentWorker`, `ResumeStore`, `SpeedLimiter`). Communicate with UI via `Sendable` snapshots/streams.
- **Strict Concurrency:** Respect `SWIFT_APPROACHABLE_CONCURRENCY = YES` and Swift 6 data-race safety. No `@unchecked Sendable` without a comment justifying why synchronization is guaranteed.
- **Observability:** Use `os.Logger` with subsystem `"com.rillport.app"` and explicit categories (`engine`, `network`, `storage`, `ui`). Do not leave `print()` statements in production code.

## Anti-AI Slop Code Rules

- **No Phantom Code:** Never write fake implementations, dummy data, or `// TODO` stubs and claim a feature is complete.
- **Minimal Viable Diff:** Scope changes strictly to the files and lines required by the active task. Do not rename or reformat untouched files.
- **No Premature Abstraction:** Do not introduce helpers, protocols, or generic abstractions before >= 2 real use cases exist.
- **Mandatory `///` Doc Comments:** Document non-trivial logic, byte-range math, retry/backoff, and platform edge cases with Swift `///` doc comments explaining *why* and key assumptions.

## Verification & Definition of Done

A feature or fix is **NOT done** until all applicable gates pass:

1. **Build & Warnings:** `xcode` MCP `BuildProject` + `XcodeListNavigatorIssues` (or `xcodebuild build`) succeeds with zero errors.
2. **Tests:** `xcode` MCP `RunAllTests` (or `bash scripts/init.sh`) passes with no skipped/relaxed assertions. Networking features must be verified against the deterministic local mock HTTP test harness.
3. **UI Quality Gate (if UI changed):** Checked against [docs/DESIGN.md](docs/DESIGN.md) and `no-ai-design-slop` / `swiftui-design-skill` (native macOS idioms, `monospacedDigit()` metrics, light/dark support, keyboard shortcuts).
4. **Harness State Updated:** Update `feature_list.json` (`passes` + `evidence`) and append a concise entry to `progress.md` (or run `handoff` for multi-session work).
