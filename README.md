# Flume

A native macOS download manager built with Swift, SwiftUI, and Swift Concurrency (`MACOSX_DEPLOYMENT_TARGET = 26.5`, `SWIFT_APPROACHABLE_CONCURRENCY = YES`).

## Features

- **Multi-Segment HTTP Engine (`F003`):** Probes remote capabilities (`HEAD` with `GET Range: bytes=0-0` fallback), splits `206 Partial Content` transfers into $N$ concurrent byte-range segments, falls back cleanly to single-stream `200 OK` when ranges are unsupported, and assembles files byte-identically with SHA-256 verification.
- **Crash-Safe Pause & Resume (`F002`):** Persists segment byte offsets in `.flumepart/manifest.json` using atomic temp-file + `fsync` + `replaceItemAt` writes, validates `ETag`/`Last-Modified`/`Content-Length` before resuming, and resolves destination filename collisions (`file (1).ext`).
- **Queue Scheduler, Retries & Speed Limiter (`F004`):** Enforces configurable `maxConcurrentDownloads`, retries transient `URLError` / `429` / `5xx` responses with exponential backoff, fails fast on `4xx`, and throttles throughput via a token-bucket `SpeedLimiter`.
- **Native macOS UI (`F005`–`F008`):**
  - `NavigationSplitView` with status/category sidebar, sortable SwiftUI `Table` with `.monospacedDigit()` metrics, trailing segment `Inspector`, and keyboard shortcuts (`⌘N`, `Space`, `⌘I`, `Delete`, `⌘F`).
  - `AddDownloadSheet` with live probe preview, drag-and-drop URL support, and automatic category subfolder routing (`Archives`, `Disk Images`, `Documents`, `Media`, `Other`).
  - `MenuBarExtra` popover with aggregate speed and `Pause All` / `Resume All`, plus a native `Settings` scene (`⌘,`) with security-scoped folder selection.
  - `Reveal in Finder` (`NSWorkspace`), `UNUserNotificationCenter` completion notifications, and on-demand streaming SHA-256 verification.
- **Offline Mock HTTP Test Harness (`F001`):** Local `Network.NWListener` HTTP/1.1 test server (`FlumeTests/Harness/MockHTTPServer.swift`) supporting seeded deterministic payloads, `206` ranges, `302` redirects, `Content-Disposition`, `ETag` mutation, mid-stream TCP drops, and artificial chunk latency.

## Project Layout

```text
Flume/
├── App/            # FlumeApp, AppState (@MainActor @Observable)
├── Core/
│   ├── Engine/     # DownloadCoordinator actor, SegmentWorker, SpeedLimiter
│   ├── Models/     # Sendable domain models (DownloadItem, SegmentState, DownloadCategory)
│   ├── Network/    # HTTPProber, RetryPolicy
│   └── Storage/    # ResumeStore, CategoryRouter, SettingsStore, ChecksumVerifier
├── Features/       # MainWindow, Inspector, AddDownload, MenuBar, Settings
└── Shared/         # DownloadFormatters, FlumeLog (os.Logger), CompletionNotifier
FlumeTests/         # Swift Testing unit & integration suite + MockHTTPServer harness
FlumeUITests/       # UI smoke tests
```

## Build & Verification

Run the baseline build and unit test suite:

```bash
bash scripts/init.sh
```

Run the UI smoke test separately:

```bash
xcodebuild test -project Flume.xcodeproj -scheme Flume -destination 'platform=macOS' -only-testing:FlumeUITests/FlumeUITests/testMainWindowAndAddSheetSmoke
```

## Documentation

- [docs/PRODUCT.md](docs/PRODUCT.md) — Product scope and non-goals
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — Module boundaries and Swift Concurrency model
- [docs/DESIGN.md](docs/DESIGN.md) — Native macOS SwiftUI design system
- [docs/RELIABILITY.md](docs/RELIABILITY.md) — Logging, crash-safe resume, and test harness rules
