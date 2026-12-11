# Rillport Engineering Progress Log

Format: `YYYY-MM-DD — Summary | Verification | Next`

## 2026-12-03 — AI Workflow & Harness Initialization
- Installed project-scoped skills in `.agents/skills/`:
  - Swift: `swiftui-expert-skill`, `swift-concurrency`
  - UI & Anti-AI-Slop: `swiftui-design-skill`, `no-ai-design-slop`, `audit-ai-design-slop`, `swiftui-liquid-glass`
  - Engineering workflow (Matt Pocock): `grill-me`, `grill-with-docs`, `to-spec`, `domain-modeling`, `tdd`, `code-review`, `improve-codebase-architecture`, `diagnosing-bugs`, `handoff`, `writing-for-agents`
  - Discovery & Graph: `find-skills`, `graphify`
- Created WalkingLabs-inspired harness: `AGENTS.md`, `docs/{PRODUCT,ARCHITECTURE,DESIGN,RELIABILITY}.md`, `feature_list.json`, `scripts/init.sh`, `.agents/hooks.json`, and `.gitignore`.
- Configured always-on Graphify (`.agents/rules/graphify.md`, `AGENTS.md`, `graphify-out/` gitignored, git post-commit rebuild hook).
- **Next:** Start `F001` (Deterministic Local Mock HTTP Test Harness) and `F002` (Models, Logging & Atomic Resume Store) using `tdd` + `swift-concurrency`.

## 2026-12-04 — F001: Deterministic Local Mock HTTP Test Harness
- Implemented `MockHTTPServer` (`Network.NWListener` on `127.0.0.1:0`), `MockRoute`, and `MockPayload` in `FlumeTests/Harness/MockHTTPServer.swift`.
- Supports deterministic seeded byte payloads with SHA-256 verification, `206 Partial Content` `Range` requests, `200 OK` non-range fallback, `302` redirects, `Content-Disposition` filename headers, `ETag` mutation, mid-stream TCP drops, and per-chunk latency injection.
- Enabled `ENABLE_OUTGOING_NETWORK_CONNECTIONS = YES` (Debug & Release) and `ENABLE_INCOMING_NETWORK_CONNECTIONS = YES` (Debug only) in `Flume.xcodeproj/project.pbxproj` so `Flume.app` and `FlumeTests` can run local `NWListener` & `URLSession` tests inside App Sandbox.
- **Verification:** `bash scripts/init.sh` (Debug build + 6/6 `FlumeTests` passing).
- **Next:** Start `F002` (Domain Models, Logging & Atomic Resume Store).

## 2026-12-04 — F002: Domain Models, Logging & Atomic Resume Store
- Added `FlumeLog` (`os.Logger` with subsystem `"com.flume.app"` and categories `engine`, `network`, `storage`, `ui`) in `Flume/Shared/Logging/FlumeLog.swift`.
- Added `nonisolated` `Sendable` domain models (`DownloadStatus`, `DownloadCategory`, `SegmentState`, `DownloadItem`) in `Flume/Core/Models/DownloadModels.swift`.
- Implemented `ResumeManifest`, `ResumeStoreError`, and `actor ResumeStore` in `Flume/Core/Storage/ResumeStore.swift` with atomic `manifest.json.tmp` + `fsync` + `replaceItemAt` persistence and collision-safe destination resolution (`name (1).ext`).
- **Verification:** `bash scripts/init.sh` (Debug build zero warnings + 10/10 `FlumeTests` passing).
- **Next:** Start `F003` (HTTP Probe & Multi-Segment Download Engine).

## 2026-12-04 — F003: HTTP Probe & Multi-Segment Download Engine
- Implemented `HTTPProber` (`HEAD` with `GET Range: bytes=0-0` fallback on 405/501, `Content-Disposition` filename extraction, `Accept-Ranges`, `ETag`, `Last-Modified`) in `Flume/Core/Network/HTTPProbe.swift`.
- Implemented `SegmentPlanner` & `SegmentWorker` (`URLSession.bytes(for:)`, 32 KB buffered writes, truncation-safe resume offsets, single-stream fallback) in `Flume/Core/Engine/SegmentWorker.swift`.
- Implemented `actor DownloadCoordinator` (probing, `TaskGroup` multi-segment transfers, throttled `AsyncStream` snapshots, pause/resume with ETag/Last-Modified validation, SHA-256 assembly) in `Flume/Core/Engine/DownloadCoordinator.swift`.
- **Verification:** `bash scripts/init.sh` (Debug build zero warnings + 14/14 `FlumeTests` passing).
- **Next:** Start `F004` (Queue Scheduler, Retries & Speed Limiter).

## 2026-12-04 — F004: Queue Scheduler, Retries & Speed Limiter
- Implemented `RetryPolicy` (exponential backoff for transient `URLError`, `429`, `5xx`; immediate failure for fatal `4xx`) in `Flume/Core/Network/RetryPolicy.swift`.
- Implemented `actor SpeedLimiter` (token-bucket throttling with 32 KB max burst cap) in `Flume/Core/Engine/SpeedLimiter.swift`.
- Integrated `maxConcurrentDownloads` queue scheduling, retry loops, global/per-download `SpeedLimiter` enforcement, and EWMA `bytesPerSecond` tracking into `DownloadCoordinator` & `SegmentWorker`.
- **Verification:** `bash scripts/init.sh` (Debug build zero warnings + 17/17 `FlumeTests` passing).
- **Next:** Start `F005` (Native macOS Main Window: `NavigationSplitView` + `Table` + Inspector).

## 2026-12-04 — F005: Native macOS Main Window (`NavigationSplitView` + `Table` + Inspector)
- Added `DownloadFormatters` (`Flume/Shared/Formatting/DownloadFormatters.swift`) and `@MainActor @Observable AppState` (`Flume/App/AppState.swift`) consuming `DownloadCoordinator.snapshotStream()`.
- Built native macOS `MainWindowView` (`NavigationSplitView`, sidebar status/category filters with `.badge(...)`, `.searchable` toolbar, `Cmd+N`, `Cmd+I`), sortable `DownloadTableView` (`.monospacedDigit()` metrics, `Space` pause/resume, `Delete` removal, context menu), and `DownloadInspectorView` (segment map, live metrics, URL, `ETag`, `SHA-256`).
- Added `remove(ids:)`, `clearCompleted()`, `pauseAll()`, and `resumeAll()` to `DownloadCoordinator`.
- **Verification:** `bash scripts/init.sh` (Debug build zero warnings + 19/19 `FlumeTests` passing); checked against `docs/DESIGN.md` and `no-ai-design-slop`.
- **Next:** Start `F006` (Add Download Sheet, Drag-and-Drop & Category Routing).

## 2026-12-04 — F006: Add Download Sheet, Drag-and-Drop & Category Routing
- Added `CategoryRouter` (`Flume/Core/Storage/CategoryRouter.swift`) for strict HTTP/HTTPS URL validation and automatic subfolder routing (`Archives`, `Disk Images`, `Documents`, `Media`, `Other`).
- Built `AddDownloadSheet` (`Flume/Features/AddDownload/AddDownloadSheet.swift`) with live debounced `HTTPProber` preview (resolved filename, byte size, `206` resumability), editable filename, category override picker, and destination path preview.
- Added `.dropDestination(for: URL.self)` onto `MainWindowView` to pre-fill and open `AddDownloadSheet` on URL drag-and-drop.
- **Verification:** `bash scripts/init.sh` (Debug build zero warnings + 21/21 `FlumeTests` passing).
- **Next:** Start `F007` (`MenuBarExtra` & Native `Settings` Scene).

## 2026-12-04 — F007: `MenuBarExtra` & Native `Settings` Scene
- Added `SettingsStore` (`Flume/Core/Storage/SettingsStore.swift`) persisting preferences in `UserDefaults` and managing security-scoped destination folder bookmarks (`ENABLE_USER_SELECTED_FILES = readwrite` in `project.pbxproj`).
- Built `MenuBarExtraView` (`Flume/Features/MenuBar/MenuBarExtraView.swift`) displaying active transfer count, aggregate speed (`.monospacedDigit()`), per-transfer progress, `Pause All` / `Resume All`, `Add URL`, and `Open Window`.
- Built native `SettingsView` (`Flume/Features/Settings/SettingsView.swift`) with `General`, `Connections`, and `Network` tabs (`Cmd+,`) wired into `FlumeApp.swift` and `AppState`.
- **Verification:** `bash scripts/init.sh` (Debug build zero warnings + 23/23 `FlumeTests` passing).
- **Next:** Start `F008` (Finder Reveal, Notifications & Checksum Verification).

## 2026-12-04 — F008: Finder Reveal, Notifications & Checksum Verification
- Added `ChecksumVerifier` (`Flume/Core/Storage/ChecksumVerifier.swift`) for streaming SHA-256 computation and match/mismatch/invalid-format comparison.
- Added `CompletionNotifier` (`Flume/Shared/Notifications/CompletionNotifier.swift`) using `UNUserNotificationCenter` when `notifyOnCompletion` is enabled.
- Wired `NSWorkspace.shared.activateFileViewerSelecting` ("Reveal in Finder") into `AppState`, `DownloadTableView` context menu, and `DownloadInspectorView`, plus on-demand SHA-256 verification UI in `DownloadInspectorView`.
- Updated `FlumeUITests/FlumeUITests.swift` with `testMainWindowAndAddSheetSmoke()`.
- **Verification:** `bash scripts/init.sh` (Debug build zero warnings + 24/24 `FlumeTests` passing) and `FlumeUITests/testMainWindowAndAddSheetSmoke` passing.
- **Status:** All 8/8 features (`F001`–`F008`) complete!

## 2026-12-07 — Fix Failed Download Resume, Adaptive Pause/Resume Icon & Backlog F009
- Fixed `DownloadCoordinator.resume(id:)` to allow resuming `.failed` downloads, persisted partial manifest on failure in `runDownload`, and updated `launchTask` to transition status to `.probing` immediately.
- Added `DownloadStatus.isPausable` and `DownloadStatus.isResumable` in `DownloadModels.swift` and wired them across `AppState`, `DownloadTableView` context menu, and `MenuBarExtraView`.
- Updated `MainWindowView` toolbar button to dynamically display `Pause` (`pause.fill`) or `Resume` (`play.fill`) based on selection state and disable when neither action applies.
- Added `F009` ("Browser Integration & Video Grabber", `passes: false`) to `feature_list.json`.
- **Verification:** `bash scripts/init.sh` (Debug build + 25/25 `FlumeTests` passing, including `DownloadEngineTests/failedDownloadResumesCleanly()`).
- **Next:** `F009` — Browser Integration & Video Grabber (when requested).

## 2026-12-07 — Persistent Download History & Startup Restore
- Added `actor HistoryStore` (`Flume/Core/Storage/HistoryStore.swift`) for crash-safe atomic persistence of `[DownloadItem]` at `Application Support/Flume/history.json`.
- Added `ResumeStore.loadAllManifests()` (`Flume/Core/Storage/ResumeStore.swift`) and `DownloadCoordinator.restorePersistedState(fallbackDestinationDirectory:)` (`Flume/Core/Engine/DownloadCoordinator.swift`) to reload completed, paused, and failed downloads on startup, normalize interrupted in-flight transfers to `.paused`, and reconcile partial byte progress from `.flumepart/manifest.json`.
- Wired `HistoryStore` and startup restoration into `AppState.init` (`Flume/App/AppState.swift`), seeding `notifiedCompletedIDs` before observing so previously completed items do not re-trigger notifications.
- **Verification:** `bash scripts/init.sh` (Debug build + 28/28 `FlumeTests` passing, including `HistoryStoreTests`).

## 2026-12-07 — Sandbox Downloads Entitlement, MacBook Default Downloads & Per-Item Bookmark
- Enabled `ENABLE_FILE_ACCESS_DOWNLOADS_FOLDER = readwrite` (Debug & Release) in `Flume.xcodeproj/project.pbxproj`.
- Added `SettingsStore.defaultMacDownloadsDirectory()` (resolving `/Users/<username>/Downloads` via `getpwuid`) and `clearDestinationBookmark()` in `Flume/Core/Storage/SettingsStore.swift`, plus `Reset` button in `SettingsView`.
- Added `destinationBookmarkData: Data?` on `DownloadItem` (`Flume/Core/Models/DownloadModels.swift`), persisted in `AppState.addDownload`, and scoped during `DownloadCoordinator.assembleAndFinalize(id:)`.
- **Verification:** `bash scripts/init.sh` (Debug build + 30/30 `FlumeTests` passing, including `SettingsStoreTests/defaultMacDownloadsDirectoryResolvesDownloads()`).

## 2026-12-07 — F009: Browser Integration & Video Grabber
- Propagated `requestHeaders` (`Cookie`, `Referer`, `User-Agent`, `Authorization`) across `DownloadItem`, `ResumeManifest`, `HTTPProber`, `SegmentWorker`, and `DownloadCoordinator`, stripping sensitive `Cookie`/`Authorization` headers from `history.json` upon `.completed`.
- Implemented pure-Swift `HLSPlaylistParser` (`Flume/Core/Media/HLSPlaylistParser.swift`) and concurrent `HLSDownloadWorker` (`Flume/Core/Engine/HLSDownloadWorker.swift`) integrated into `DownloadCoordinator` for `.m3u8` master/media playlists without bundling `ffmpeg`.
- Implemented hybrid browser handoff via `BrowserHandoffParser` (`flume://download` & `flume://grab`), `actor LocalIPCServer` (`127.0.0.1:49152`), `Flume-Info.plist` (`CFBundleURLTypes`), `ENABLE_INCOMING_NETWORK_CONNECTIONS = YES` in Release, and `.onOpenURL` in `FlumeApp.swift`.
- Wired `AppState`, `AddDownloadSheet` (pre-filled headers badge + HLS quality variant picker), and `SettingsView` ("Browser" tab with IPC status & Auto-Start toggle).
- Created Chrome/Chromium MV3 extension in `BrowserExtensions/chrome-mv3/` (`manifest.json`, `background.js`, `popup.html`, `popup.css`, `popup.js`) with download interception, context menu, media stream sniffer, and toolbar badge/popup.
- **Verification:** `graphify update .` + `bash scripts/init.sh` (Debug build zero warnings + 37/37 `FlumeTests` passing, including `HLSPlaylistParserTests`, `HLSDownloadTests`, and `BrowserHandoffTests`).
- **Status:** All 9/9 features (`F001`–`F009`) complete!

## 2026-12-07 — Auto-Managed Video Engine (Opsi 2A) & Extension DASH Cleanup
- Disabled App Sandbox (`ENABLE_APP_SANDBOX = NO`) in `Flume.xcodeproj/project.pbxproj` for non-App-Store DMG distribution and updated `docs/PRODUCT.md`.
- Added `DownloadKind` (`direct` vs `page`) to `DownloadItem` & `BrowserHandoffPayload`, `actor VideoEngineManager` (`Flume/Core/Media/VideoEngineManager.swift` auto-downloading `yt-dlp_macos` & `ffmpeg` to `Application Support/Flume/bin/`), and `YTDLPWorker` (`Flume/Core/Engine/YTDLPWorker.swift`) wired into `DownloadCoordinator`.
- Added Video Engine install/update UI in `SettingsView` ("Browser" tab) and page-mode handling in `AddDownloadSheet`.
- Updated Chrome MV3 extension (`background.js` & `content.js`) to filter DASH `bytestart`/`byteend` chunks and `< 300 KB` fragments, and route `blob:` MSE videos (YouTube, Threads, Instagram) to `kind: "page"` with closest post permalink resolution.
- **Verification:** `bash scripts/init.sh` (Debug build zero warnings + 39/39 `FlumeTests` passing, including `YTDLPProgressTests`).

## 2026-12-07 — Pure-Swift Threads Extractor & YouTube/Instagram Handoff Fixes
- Fixed `YTDLPWorker.swift` to avoid forcing Chrome `Cookie`/`User-Agent` headers on YouTube (restoring native client format selection) and to write a Netscape `cookies.txt` jar for authenticated Instagram downloads.
- Fixed `BrowserExtensions/chrome-mv3/content.js` permalink resolution to avoid grabbing YouTube sidebar recommendations, support Instagram `/p/`, `/reels/`, `/tv/`, `/stories/` links, strip `/media` on Threads post URLs, and gracefully handle invalidated extension contexts.
- Implemented pure-Swift `ThreadsExtractor` (`Flume/Core/Media/ThreadsExtractor.swift`) and wired it into `DownloadCoordinator.swift` to resolve progressive `.mp4` URLs from Threads SSR `"video_versions"` metadata.
- **Verification:** `graphify update .` + `bash scripts/init.sh` (Debug build + 43/43 `FlumeTests` passing, including `ThreadsExtractorTests`).

## 2026-12-07 — TikTok Feed Permalink Fix & Technical Debt Documentation
- Updated `BrowserExtensions/chrome-mv3/content.js` to detect TikTok feed cards (`data-e2e="recommend-list-item-container"`, `a[href*="/video/"]`, `a[href*="/photo/"]`) and extract `xgwrapper` video IDs with author handles on `/id-ID/` / For You feeds.
- Created `docs/TECH_DEBT.md` documenting platform extractor fragilities, non-sandbox DMG/notarization trade-offs, IPC/cookie security gaps, QuickTime codec compatibility, and HLS/yt-dlp engine limitations.

## 2026-12-07 — Native Liquid Glass AppIcon (5D Center Plunge) & Extension Branding
- Installed `Flume/AppIcon.icon` (`icon.json` + geometric `front.svg` / `back.svg` layers for Option 5D "Center Plunge") and removed the empty `Flume/Assets.xcassets/AppIcon.appiconset` folder.
- Exported Chrome MV3 extension icons (`icon-{16,32,48,128}.png`) via `ictool` and added monochrome `flume-mark.svg` to `BrowserExtensions/chrome-mv3/icons/`.
- Wired extension icons into `manifest.json`, floating `"Download with Flume"` pill button in `content.js`, and popup header + download buttons (`popup.html`, `popup.css`, `popup.js`).
- **Verification:** `bash scripts/init.sh` (Debug build + 43/43 `FlumeTests` passing); verified `AppIcon.icns`, `Assets.car`, and `CFBundleIconName = AppIcon` inside `Flume.app`.

## 2026-12-07 — README Installation & Usage Guide (`34c38ee`)
- Rewrote `README.md` with installation instructions, ad-hoc Gatekeeper first-launch notes, browser extension setup, and feature usage guide.

## 2026-12-08 — Universal DMG Packaging & Extension Offline Handoff UX (`687865c`, `ea8ec11`)
- Added `scripts/package-dmg.sh` to run `FlumeTests`, build a Universal (`arm64` + `x86_64`) Release `Flume.app` with ad-hoc signing (`codesign`), package a compressed `Flume-<version>.dmg` + `.sha256` checksum, and optionally publish GitHub Releases via `gh release create`; added `dist/`, `*.dmg`, and `*.dmg.sha256` to `.gitignore`.
- Added `BrowserExtensions/chrome-mv3/handoff.{html,js,css}` so `flume://` fallback opens a guided handoff tab that polls `http://127.0.0.1:<port>/health`, reports when `Flume.app` is not running/installed, and offers a `Download in Chrome Instead` fallback.
- Added a 1200ms `AbortController` timeout and `allowSchemeFallback` flag in `BrowserExtensions/chrome-mv3/background.js`, and removed the `webRequest` permission and `Detected Media` sniffing UI from `manifest.json`, `background.js`, and `popup.{html,css,js}`.

## 2026-12-08 — Bundled MV3 Extension, In-App Setup & README Screenshots (`bf3b5a2`, `2c7a9b4`, `5520e09`)
- Bundled `BrowserExtensions/chrome-mv3` inside `Flume.app` (`Flume.xcodeproj/project.pbxproj`) and added `BrowserExtensionInstaller` (`Flume/Core/Integration/BrowserExtensionInstaller.swift`) to export the extension into a user-accessible `Flume Extension` folder and detect installed/running Chromium browsers (`Chrome`, `Brave`, `Arc`, `Edge`, `Vivaldi`).
- Added `SettingsTab` (`Flume/App/AppState.swift`) and simplified in-app extension onboarding in `MainWindowView.swift`, `SettingsView.swift`, and `scripts/package-dmg.sh` release notes, plus unit tests in `FlumeTests/Core/BrowserExtensionInstallerTests.swift`.
- Added app and browser extension preview screenshots in `docs/images/{app-main-window,app-add-download,extension-instagram,extension-youtube}.jpg` and linked them in `README.md`.

## 2026-12-08 — Security Hardening (`v1.0.0`) & MIT License (`98acfd3`, `e8915dd`)
- Hardened `LocalIPCServer` (`Flume/Core/Integration/LocalIPCServer.swift`) and `BrowserExtensions/chrome-mv3/background.js`: replaced `Access-Control-Allow-Origin: *` with extension-origin validation (`chrome-extension://`, `safari-web-extension://`, `moz-extension://`) and required `X-Flume-Extension: 1` + allowed `Origin` on `POST /v1/download`.
- Added `ResumeStore.sanitizeFilename(_:)` (`Flume/Core/Storage/ResumeStore.swift`) and path-prefix containment in `resolveUniqueDestination`, `DownloadCoordinator.addDownload`, and `BrowserHandoffParser` to prevent directory traversal.
- Hardened `VideoEngineManager` (`Flume/Core/Media/VideoEngineManager.swift`) with `BinarySpec` verification: `yt-dlp_macos` is verified against `SHA2-256SUMS` and `SecStaticCodeCheckValidity`, and `ffmpeg-static` (`b6.1.1`) is verified against pinned `arm64`/`x86_64` SHA-256 hashes.
- Added security unit tests in `BrowserHandoffTests.swift`, `ResumeStoreTests.swift`, and `VideoEngineManagerTests.swift`.
- Added MIT `LICENSE` and centered app icon header to `README.md`.

## 2026-12-08 — Harness Enforcement & Task Tracking Rules
- Updated `AGENTS.md` (`Default Workflow Triggers`) to require `feature_list.json` entries for new planned features beyond `F001`–`F009` and `progress.md` updates for ad-hoc tasks (bugfix, security, packaging, refactor, significant docs).
- Added `.agents/hooks/progress-guard.sh` and registered it as a `Stop` hook in `.agents/hooks.json` so turns modifying `Flume/`, `FlumeTests/`, `FlumeUITests/`, `BrowserExtensions/`, `scripts/`, or `Flume.xcodeproj/` without updating `progress.md` are prompted to log before stopping.
- **Verification:** Validated `.agents/hooks.json` JSON syntax and tested `.agents/hooks/progress-guard.sh` against `NO_TOOL_CALL` (`continuationActive: false` and `true`).

## 2026-12-09 — Brand & Codebase Rename (`Flume` → `Rillport`)
- Renamed Xcode project, targets, synchronized root groups, plist, and entry points (`Rillport.xcodeproj`, `Rillport/`, `RillportTests/`, `RillportUITests/`, `Rillport-Info.plist`, `RillportApp.swift`, `RillportLog.swift`).
- Updated bundle identifiers to `com.heryhamzah.Rillport{,Tests,UITests}`, `os.Logger` subsystem & `NSError` domain to `com.rillport.app`, `UserDefaults`/`@AppStorage` keys to `rillport.*`, staging directory extension to `.rillportpart`, and `Application Support/Rillport/` paths (clean break).
- Updated custom URL scheme to `rillport://`, IPC queues/header to `com.rillport.ipc*` / `X-Rillport-Extension`, extension installer folder to `Rillport Extension`, and Chrome MV3 extension (`BrowserExtensions/chrome-mv3/`) UI/protocol/GitHub links (`HeryHamzah/Rillport`).
- Updated `scripts/{init,package-dmg}.sh`, `.agents/hooks/*.sh`, `AGENTS.md`, `README.md`, `docs/*.md`, and `feature_list.json`; deferred `AppIcon.icon`, extension icons, and `docs/images/*.jpg` to a separate icon redesign phase.
- **Verification:** `bash scripts/init.sh` (Debug build + 52/52 `RillportTests` passing), `RillportUITests/testMainWindowAndAddSheetSmoke` passing, `bash scripts/package-dmg.sh` (`dist/Rillport-1.0.dmg` Universal `x86_64 arm64` + ad-hoc codesign verified), and `graphify update .` rebuilt (861 nodes, 2046 edges).
- **Next:** Design and replace `AppIcon.icon`, extension icons, and `docs/images/*.jpg`, and optionally rename the local workspace folder & GitHub repository to `Rillport`.

## 2026-12-09 — Rillport AppIcon & Chrome Extension Branding (Opsi 1D: Abyssal Chamfer)
- Replaced `Rillport/AppIcon.icon/` (`icon.json`, `Assets/front.svg`, `Assets/back.svg`) with the selected **1D Abyssal Chamfer** design (45° beveled "R" arch + faceted plunge arrow on Midnight Navy).
- Exported `icon-{16,32,48,128}.png` via `ictool` into `BrowserExtensions/chrome-mv3/icons/`, replaced `flume-mark.svg` with `rillport-mark.svg`, and updated the inline SVG glyph in `BrowserExtensions/chrome-mv3/content.js`.
- **Verification:** `bash scripts/init.sh` (Debug build + 52/52 `RillportTests` passing), `manifest.json` JSON validated, and `Rillport.app` bundle verified with `AppIcon.icns`, `Assets.car`, and `CFBundleIconName = AppIcon`.

## 2026-12-09 — Fix Sidebar Traffic Light Overlap (`MainWindowView`)
- Diagnosed sidebar vertical overflow (`SystemSplitView` expanding to `1099.5pt`, clipping `Transfers`/`All Downloads` above the window and overlapping `Downloading` with the traffic lights): caused by `.fixedSize(horizontal: false, vertical: true)` on `browserSetupBanner`'s description `Text` inside `NavigationSplitView`'s sidebar, which resurfaced after `f13ef08` reset `@AppStorage("rillport.didDismissBrowserBanner")` to `false`.
- Moved `browserSetupBanner` into `.safeAreaInset(edge: .bottom, spacing: 0)` on `List` and removed `.fixedSize(horizontal: false, vertical: true)` in `Rillport/Features/MainWindow/MainWindowView.swift`.
- Added regression test `FormattingAndStateTests/sidebarDoesNotOverlapTrafficLights()` in `RillportTests/Shared/FormattingAndStateTests.swift`.
- **Verification:** `bash scripts/init.sh` (Debug build + all `RillportTests` passing including `sidebarDoesNotOverlapTrafficLights()`).

## 2026-12-09 — Fix Threads/Instagram Permalink Resolution, YouTube JS Runtime & `yt-dlp` Pipe Deadlock
- **Extension (`BrowserExtensions/chrome-mv3/content.js`):** Added `[data-pressable-container="true"]` and increased ancestor climb depth to `18` so Threads feed posts resolve to `/@user/post/...` instead of falling back to `https://www.threads.com/`; filtered out Instagram `/reels/audio/` links and normalized `/p|reel|reels|tv/<id>/` URLs.
- **Engine (`YTDLPWorker.swift`, `DownloadCoordinator.swift`):** Fixed >64 KB `stderrPipe` deadlock using `readabilityHandler` + `OSAllocatedUnfairLock<Data>` and registered `terminationHandler` before `process.run()` via `AsyncStream.makeStream`; added `YTDLPWorker.detectJSRuntimeArg()` (`--js-runtimes`) for YouTube EJS extraction; added `yt-dlp` fallback in `DownloadCoordinator` when `ThreadsExtractor` fails on a valid `/post/` URL and a clear error when a Threads URL lacks a post permalink.
- **Verification:** Node DOM test for `content.js` (Threads & Instagram), `bash scripts/init.sh` (Debug build + 55/55 `RillportTests` passing including `stderrOver64KBDoesNotDeadlock()` and `detectsJSRuntimeFromEnvironmentPath()`).

## 2026-12-09 — README Screenshots & GitHub Release `v1.0.0` (`f3032b2`)
- Updated `docs/images/{app-main-window,app-add-download,extension-youtube,extension-instagram,extension-tiktok,extension-threads}.jpg` with Rillport screenshots and arranged the extension previews in a 2×2 grid in `README.md`.
- Standardized `MARKETING_VERSION` to `1.0.0` in `Rillport.xcodeproj/project.pbxproj` and updated `scripts/package-dmg.sh` with a `tw93/Mole`-inspired release header, plain-language `### Changelog`, and `xattr` install snippet.
- **Verification:** `bash scripts/package-dmg.sh --release` (55/55 `RillportTests` passing, Universal `x86_64 arm64` Release build, ad-hoc codesign verified, `dist/Rillport-1.0.0.dmg` + `.sha256` published to `https://github.com/HeryHamzah/Rillport/releases/tag/v1.0.0`).

## 2026-12-09 — Fix Cross-Origin Redirect HTTP 401 on GitHub/CDN Assets (`HTTPProber`, `DownloadCoordinator`)
- Diagnosed `Probe warning: Server returned HTTP 401 (unauthorized)` when downloading GitHub release assets via the browser extension: `URLSession` forwarded browser `Cookie`/`Authorization` headers across the `github.com` → `objects.githubusercontent.com` redirect, causing S3 presigned URLs to reject `HEAD` with `401`.
- Added `CrossOriginRedirectDelegate` and `HTTPProber.headersForResolvedURL(_:originalURL:resolvedURL:)` in `Rillport/Core/Network/HTTPProbe.swift` to strip `Cookie` and `Authorization` on cross-host redirects, expanded `HEAD` → `GET Range: bytes=0-0` fallback to `401`/`403`/`405`/`501`, and sanitized segment headers in `DownloadCoordinator.executeSegments`.
- Added `DownloadEngineTests/crossOriginRedirectStripsSensitiveHeadersAndAvoids401()` and `DownloadEngineTests/head401WithCookieFallsBackToUnauthenticatedHead()` in `RillportTests/Core/DownloadEngineTests.swift`; `HTTPProber.probe` also retries `HEAD` without `Cookie`/`Authorization` on `401`/`403` before failing preview probes.
- **Verification:** `bash scripts/init.sh` (Debug build + 57/57 `RillportTests` passing).

## 2026-12-11 — F010: v1.0.1 Copywriting, UI/UX Refresh & IDM-Style Floating Popups
- **Copywriting & UI/UX Refresh:** Replaced technical jargon (`Probing…`, `Assembling…`, `Range Support: Yes (206)`, `ETag`, `Probe warning`) with plain English across `DownloadModels` (`DownloadStatus.plainLabel`), `DownloadTableView` (with inline quick-action buttons), `MainWindowView` (with bottom status footer), `AddDownloadSheet` (with smart clipboard URL prefill, `Download Later`, and category folder memory), `MenuBarExtraView`, and `SettingsView` (`Speed & Queue`, `Web Video Engine`, popup toggles, and remembered category folder reset). Refreshed `DownloadInspectorView` with a file-icon header card, quick actions, unified `SegmentedProgressBar`, and collapsible `Verification & Technical Details`.
- **IDM-Style Floating Popups (`FloatingWindowPresenter`):** Added standalone `NSWindow`-backed `DownloadFileInfoView` (opens over browser without forcing Main Window open; supports per-category remembered folders and `Download Later` paused enqueueing) and `DownloadProgressWindowView` (live `%` window title, `Status` / `Speed Limit` / `On Completion` tabs, and collapsible multi-connection progress details).
- **Engine, Storage & Versioning:** Updated `DownloadCoordinator.enqueue(startImmediately: false)` to initialize as `.paused`, added per-category remembered folders & popup preferences to `SettingsStore`, and bumped `MARKETING_VERSION` to `1.0.1` in `Rillport.xcodeproj/project.pbxproj`.
- **Verification:** `bash scripts/init.sh` (Debug build + 61/61 `RillportTests` passing, including `SettingsStoreTests/categoryFoldersAndPopupPreferences()`, `DownloadEngineTests/downloadLaterEnqueuesPausedAndDoesNotAutoStart()`, `FormattingAndStateTests/plainEnglishStatusLabelsAndCompletionActions()`, and `FormattingAndStateTests/handleBrowserHandoffUsesFloatingPromptWithoutOpeningAddSheet()`) and `graphify update .` rebuilt (`970 nodes, 2104 edges`). Note: `RillportUITests` was cancelled after hanging on UI Runner launch in background.

## 2026-12-11 — Fix Progress Popup Cancel Behavior (`DownloadProgressWindowView`)
- Fixed `Cancel` button in `Rillport/Features/Popups/DownloadProgressWindowView.swift` so it pauses an active/queued download (`appState.pause(id: item.id)`) and closes the popup instead of deleting the item from the download list.
- **Verification:** `bash scripts/init.sh` (Debug build + 61/61 `RillportTests` passing).

## 2026-12-11 — Context-Aware Copy Link, Download Again & Video Page Auto-Detection
- Diagnosed HTML download bug when copying & re-pasting Instagram/Threads links from history: `AddDownloadSheet` defaulted `kind` to `.direct`, causing `DownloadCoordinator` to download the post's HTML webpage (~700 KB) instead of extracting video.
- Added `DownloadKind.infer(from:)`, `DownloadItem.copyLinkLabel` (`"Copy Page Link"` vs `"Copy Download Link"`), and `DownloadItem.sourceLinkLabel` in `Rillport/Core/Models/DownloadModels.swift`, plus `HTTPProbeResult.isHTMLPage` warning in `Rillport/Core/Network/HTTPProbe.swift`.
- Added `AppState.downloadAgain(_:)` and `AppState.openInBrowser(_:)` in `Rillport/App/AppState.swift`; wired context-aware labels, `"Download Again"`, `"Open Page in Browser"`, and video-page URL auto-detection across `DownloadTableView`, `DownloadInspectorView`, `AddDownloadSheet`, `DownloadFileInfoView`, `DownloadProgressWindowView`, and `MainWindowView`.
- **Verification:** `bash scripts/init.sh` (Debug build + 62/62 `RillportTests` passing including `FormattingAndStateTests/downloadKindInferenceAndCopyLabels()`) and `graphify update .`.

## 2026-12-11 — Fix ThreadsExtractor Comment-Video Leak (`ThreadsExtractor`)
- Fixed `ThreadsExtractor.extractVideoURL(fromHTML:shortcode:)` in `Rillport/Core/Media/ThreadsExtractor.swift` to scope `"video_versions"` extraction strictly to the enclosing `{ ... }` JSON object around `"code":"<shortcode>"` (capturing `"video_versions"` before `"code"` and never leaking into reply/comment posts when the target post has `"video_versions":null`).
- Added regression tests `extractsVideoVersionsAppearingBeforeShortcodeInRealThreadsOrder()` and `doesNotLeakIntoCommentVideoWhenTargetPostHasNullVideoVersions()` in `RillportTests/Core/ThreadsExtractorTests.swift`.
- **Verification:** `bash scripts/init.sh` (Debug build + 64/64 `RillportTests` passing) and `graphify update .`.

## 2026-12-11 — Release v1.0.1 Documentation, Changelog & DMG Packaging
- Updated `docs/images/{app-main-window,app-add-download,extension-threads}.jpg`, `README.md`, `CHANGELOG.md`, and `scripts/package-dmg.sh` release notes with changes since `v1.0.0`.
- **Verification:** `bash scripts/package-dmg.sh --release` (runs `RillportTests`, builds Universal `arm64 + x86_64` Release `Rillport-1.0.1.dmg`, and publishes GitHub Release `v1.0.1`).

## 2026-12-11 — Fix 1-Byte Download Bug When HEAD Omits Content-Length (`HTTPProber`, `SegmentWorker`)
- Fixed `HTTPProber.probe` in `Rillport/Core/Network/HTTPProbe.swift` to also fall back to `probeWithRangeGet` (`GET Range: bytes=0-0`) when `HEAD` returns `Accept-Ranges: bytes` without `Content-Length` (such as `sub-scene.com`), resolving total byte size from `Content-Range`.
- Fixed `SegmentWorker.download` in `Rillport/Core/Engine/SegmentWorker.swift` and `DownloadCoordinator.executeSegments` to require `supportsRanges && hasKnownLength` before sending `Range:` headers, preventing `Range: bytes=0-0` (1-byte downloads) when `totalBytes` is unknown.
- Added regression test `DownloadEngineTests/segmentWorkerIgnoresRangesWhenLengthUnknown()`.
- **Verification:** `bash scripts/init.sh` (Debug build + 65/65 `RillportTests` passing).
