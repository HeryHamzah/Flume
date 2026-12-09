# Product Specification — Rillport

Rillport is a native macOS download accelerator and manager inspired by Internet Download Manager (IDM), engineered with Swift, Swift Concurrency, and native macOS SwiftUI.

## Target Users & Value Proposition

macOS power users who download large installers, archives, datasets, media, and ISOs and want:
- Reliable multi-connection segment acceleration (`Range` / `206 Partial Content`)
- Rock-solid pause, resume, and crash recovery across sleep/network drops
- Clean native macOS queue management, speed limits, and instant Finder integration

## Core Capabilities (v1 Scope)

1. **Multi-Segment Download Engine**
   - Probe target URL (`HEAD` or `GET Range: bytes=0-0`) for `Content-Length`, `Accept-Ranges: bytes`, `ETag`, `Last-Modified`, and `Content-Disposition` filename.
   - Split range-capable downloads into configurable concurrent segments (default 4–8); fall back gracefully to single-stream download when `Accept-Ranges` is unsupported.
2. **Pause, Resume & Crash Recovery**
   - Persist download metadata and completed byte ranges atomically so downloads survive pause, app restart, or unexpected termination.
   - Validate `ETag` / `Last-Modified` before resuming to prevent silent file corruption if the remote file changed.
3. **Queue & Scheduler**
   - Configurable max concurrent active downloads, per-download or global bandwidth throttling, and retry with exponential backoff for transient errors.
4. **Native macOS UX**
   - Main window (`NavigationSplitView` + `Table` + `Inspector`), `MenuBarExtra` quick monitor/add-URL popover, drag-and-drop URLs, clipboard URL detection (opt-in), category auto-routing (Archives, Disk Images, Documents, Media, Other), and SHA-256 checksum verification.
5. **macOS System Integration**
   - Security-scoped bookmark / user-selected destination folder handling, native `UserNotifications`, and "Reveal in Finder".

## Non-Goals (Out of Scope for v1)

- BitTorrent / magnet link client
- Built-in media transcoding / ffmpeg bundling inside `.app` (for non-App-Store DMG distribution, Rillport optionally auto-downloads `yt-dlp` and `ffmpeg` on demand into `Application Support/Rillport/bin/` for social/DASH sites)
- Chrome/Safari browser extension (planned post-v1 via local IPC / custom URL scheme `rillport://`)
- Cloud sync / account login
