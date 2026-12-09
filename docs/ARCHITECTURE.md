# Architecture — Rillport

## Target Source Layout

```text
Rillport/
├── App/
│   ├── RillportApp.swift              # Scenes: WindowGroup, Settings, MenuBarExtra
│   └── AppState.swift              # @MainActor @Observable app-level coordination
├── Core/
│   ├── Models/                     # Sendable value types (DownloadItem, SegmentState, Category)
│   ├── Engine/                     # DownloadCoordinator actor, SegmentWorker, SpeedLimiter
│   ├── Network/                    # HTTP probing, Range request execution, retry policy
│   └── Storage/                    # Atomic resume manifest (.rillportdownload) & file assembly
├── Features/
│   ├── MainWindow/                 # NavigationSplitView, DownloadTableView, Toolbar
│   ├── Inspector/                  # Segment progress bars, throughput chart, headers/logs
│   ├── AddDownload/                # Add URL sheet, filename/category/destination picker
│   ├── MenuBar/                    # Compact active-transfer popover
│   └── Settings/                   # Connections, throttling, folders, categories
└── Shared/
    ├── Formatting/                 # ByteCount, speed, ETA formatters
    └── Logging/                    # os.Logger subsystem helpers
RillportTests/
├── Harness/                        # Deterministic local mock HTTP server (NWListener / URLProtocol)
└── Core/                           # Engine, Range assembly, Resume, Limiter unit tests
```

## Concurrency & State Model

Project settings use `SWIFT_VERSION = 5.0` with `SWIFT_APPROACHABLE_CONCURRENCY = YES` and `MACOSX_DEPLOYMENT_TARGET = 26.5`.

1. **Actor Isolation:**
   - `DownloadCoordinator` (actor) owns active tasks, queue slots, and state transitions (`queued`, `probing`, `downloading`, `paused`, `assembling`, `completed`, `failed`).
   - `SegmentWorker` executes individual byte-range streams using `URLSession.bytes(for:)` or `URLSessionDataDelegate` bridged cleanly with structured concurrency (`TaskGroup`), writing chunks at exact offsets via `FileHandle` / `POSIX` pwrite or per-segment staging files.
2. **UI State Boundary:**
   - `AppState` is `@MainActor @Observable` and consumes throttled `AsyncStream<[DownloadSnapshot]>` updates (~4–10 Hz during active transfers) so SwiftUI never re-renders on every 16 KB packet.
3. **Sendable Discipline:**
   - All models crossing between `Core` actors and `@MainActor` UI must be immutable `Sendable` structs/enums.

## Multi-Segment Download Lifecycle

1. **Probe:** Resolve redirects, inspect `Content-Length`, `Accept-Ranges`, `ETag`, `Last-Modified`, and filename.
2. **Allocate:** Create staging directory (`<filename>.rillportpart/`) with `manifest.json` + segment byte ranges.
3. **Transfer:** Launch up to $N$ concurrent range tasks; flush completed byte offsets to manifest periodically.
4. **Assemble & Verify:** Concatenate/verify contiguous byte coverage, compute optional SHA-256, atomically move to final destination (handling filename collisions `file (1).ext`), clean staging files.
