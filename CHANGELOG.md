# Changelog

All notable changes to Rillport are documented in this file.

## [1.0.1] — 2026-12-11

### Added
- **IDM-Style Floating Popups (`FloatingWindowPresenter`):**
  - **Download File Info:** Clicking **Download with Rillport** in the browser now opens a standalone floating prompt directly over the browser without forcing the Main Window open when Rillport is running in the menu bar. Includes file icon & size preview, **Remember this folder for `<Category>`**, **Download Later** (saves paused without auto-starting), and **Start Download**.
  - **Download Status Progress Window:** Compact floating progress window with live percentage in the title bar, **Status** / **Speed Limit** (per-download throttling) / **On Completion** (`Do nothing`, `Show in Finder`, `Open file`, auto-close) tabs, and collapsible **Show/Hide Details** multi-connection progress view.
- **UI/UX & Copywriting Polish:**
  - Plain-English copywriting across the table, inspector, add dialog, menu bar, and settings (replacing technical terms like `Probing…`, `Assembling…`, and `Range Support: Yes (206)`).
  - Refreshed Inspector with a native file-icon header card, quick-action buttons, unified segmented connection bar, and collapsible **Verification & Technical Details** (`Source Link`, `Server Tag`, `SHA-256`).
  - Inline quick-action buttons on table rows, bottom status footer, smart clipboard URL prefill when pressing `⌘N`, and **Download Again** / **Open Page in Browser** actions.
  - Context-aware **Copy Download Link** vs **Copy Page Link** labels plus automatic detection of pasted social/video page URLs (`Instagram`, `Threads`, `YouTube`, `TikTok`, etc.) and HTML response warnings in `HTTPProber`.

### Fixed
- **Cross-Origin Redirect `401` on GitHub/CDN Assets (`c7782e3`):** Stripped `Cookie` and `Authorization` headers across cross-host redirects and retried unauthenticated `HEAD`/`GET Range` probes on `401`/`403`.
- **Threads Comment-Video Leak (`ThreadsExtractor`):** Scoped `"video_versions"` extraction strictly to the enclosing JSON object of the target post shortcode so posts with `"video_versions": null` no longer pull a video from replies/comments below.
- **Progress Popup `Cancel` Behavior:** Clicking **Cancel** in the floating Download Status window now pauses the download and closes the popup instead of deleting the item from the list.
- **Download Later Queueing:** Enqueueing with `startImmediately: false` now initializes as `.paused` so finishing another active transfer will not auto-start a deferred item.

## [1.0.0] — 2026-12-09

- Initial release with multi-segment HTTP download engine, crash-safe resume store, queue scheduler & speed limiter, native macOS SwiftUI interface, Chrome/Chromium MV3 browser extension, HLS downloader, and auto-managed `yt-dlp` + `ffmpeg` video support.
