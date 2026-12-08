<div align="center">
  <img src="BrowserExtensions/chrome-mv3/icons/icon-128.png" width="96" height="96" alt="Flume App Icon" />
  <h1>Flume</h1>
  <p>A native macOS download manager and media grabber inspired by Internet Download Manager (IDM), engineered with Swift, SwiftUI, and Swift Concurrency.</p>
</div>

| Main Window & Inspector | Add Download |
| :---: | :---: |
| ![Flume Main Window](docs/images/app-main-window.jpg) | ![Flume Add Download](docs/images/app-add-download.jpg) |

---

## Requirements

- **macOS 26.5+** (`MACOSX_DEPLOYMENT_TARGET = 26.5`)
- **Building from source:** Xcode 26+ (Swift / macOS SDK 26.5)
- **Browser integration (optional):** Google Chrome or any Chromium-based browser (Brave, Arc, Edge, Vivaldi) supporting Manifest V3 extensions

---

## Features

- **Multi-Segment HTTP Engine:** Probes servers with `HEAD` (falling back to `GET Range: bytes=0-0` on `405`/`501`), splits `206 Partial Content` transfers into configurable concurrent segments (1–16 connections, default 4), falls back cleanly to single-stream `200 OK` when ranges are unsupported, and assembles files byte-identically.
- **Crash-Safe Pause, Resume & History:** Persists segment byte offsets atomically in `.flumepart/manifest.json` (`tmp` + `fsync` + `replaceItemAt`) and download history in `Application Support/Flume/history.json`. Validates `ETag`, `Last-Modified`, and `Content-Length` before resuming and resolves filename collisions automatically (`file (1).ext`).
- **Queue Scheduler, Retries & Speed Limiter:** Enforces `maxConcurrentDownloads` (1–8, default 3), retries transient `URLError` / `429` / `5xx` responses with exponential backoff, fails fast on fatal `4xx` errors, and throttles throughput with a token-bucket `SpeedLimiter`.
- **Browser Integration & Video Grabber:**
  - **Chrome / Chromium MV3 Extension (`BrowserExtensions/chrome-mv3/`):** Intercepts browser downloads, adds a **"Download with Flume"** context menu (links, video, audio), and shows a floating **"Download with Flume"** overlay on web videos.
  - **Hybrid Handoff:** Sends URL, filename, `Cookie`, `Referer`, and `User-Agent` headers over loopback HTTP IPC (`127.0.0.1:49152`), falling back automatically to the `flume://` URL scheme when `Flume.app` is closed.
  - **Streaming & Social Media:** Pure-Swift HLS playlist parser & concurrent downloader (with quality variant selection), pure-Swift Threads video extractor, and auto-managed `yt-dlp` + `ffmpeg` support for YouTube, Instagram, TikTok, and other sites.
- **Native macOS UI:**
  - `NavigationSplitView` sidebar (status filters + categories), sortable SwiftUI `Table` with `.monospacedDigit()` metrics, trailing `Inspector` (`⌘I`) with per-segment progress, and `AddDownloadSheet` (`⌘N`) with live probe preview and drag-and-drop URL support.
  - `MenuBarExtra` popover showing active transfers, aggregate speed, and `Pause All` / `Resume All`.
  - `Reveal in Finder`, native completion notifications (`UNUserNotificationCenter`), and on-demand streaming SHA-256 verification.

---

## Installation

### Option 1: Download Prebuilt App (GitHub Releases)

> Download the latest `.dmg` from the [Releases](https://github.com/HeryHamzah/Flume/releases) page.

1. Download the latest `Flume.dmg` from **Releases**.
2. Open the `.dmg` and drag **Flume.app** into your **Applications** folder.
3. **First launch (expected Gatekeeper prompt):** Because this build is not Apple-notarized yet, macOS will display **""Flume" Not Opened — Apple could not verify "Flume" is free of malware…"** with **Move to Trash** and **Done** buttons:
   1. Click **Done** (do **not** click *Move to Trash*).
   2. Open **System Settings → Privacy & Security**, scroll to **Security**, and click **Open Anyway** next to *"Flume was blocked…"*.
   3. Alternatively, remove the quarantine attribute once in Terminal:
      ```bash
      xattr -dr com.apple.quarantine /Applications/Flume.app
      ```

### Option 2: Build from Source (Xcode / CLI)

1. Clone the repository:
   ```bash
   git clone https://github.com/HeryHamzah/Flume.git
   cd Flume
   ```
2. **Using Xcode:**
   - Open `Flume.xcodeproj` in Xcode.
   - Select the **Flume** scheme and **My Mac** as the destination.
   - If needed, set your team under **Flume target → Signing & Capabilities → Team** (or choose **Sign to Run Locally**).
   - Press **⌘R** to run, or **Product → Archive** / copy the built `Flume.app` to `/Applications`.
3. **Using CLI (`xcodebuild`):**
   ```bash
   xcodebuild -project Flume.xcodeproj -scheme Flume -configuration Release -destination 'platform=macOS' -derivedDataPath build build
   cp -R build/Build/Products/Release/Flume.app /Applications/
   ```

> **Note on App Sandbox:** `Flume.xcodeproj` sets `ENABLE_APP_SANDBOX = NO` so the app can invoke auto-downloaded `yt-dlp` and `ffmpeg` binaries for DASH/MSE video extraction.

---

## Browser Extension Setup (Chrome / Chromium)

Flume bundles its Manifest V3 extension inside `Flume.app` for Google Chrome, Brave, Arc, Edge, and Vivaldi — no repository clone required. Once installed, Flume automatically catches browser downloads and adds a floating **Download with Flume** button on web videos (YouTube, Instagram, TikTok, Threads, and direct MP4/HLS streams):

| YouTube | Instagram |
| :---: | :---: |
| ![Download with Flume on YouTube](docs/images/extension-youtube.jpg) | ![Download with Flume on Instagram](docs/images/extension-instagram.jpg) |

**How to install:**

1. Open **Settings** in Flume (click the **Settings** gear icon in the toolbar, press `⌘,`, or click **Open Browser Setup** in the sidebar) and select the **Browser** tab.
2. Click **Copy Link & Open Chrome** (or your detected Chromium browser), then paste (`⌘V`) `chrome://extensions` into the address bar.
3. Turn on **Developer mode** (top-right switch), then **refresh the tab (`⌘R`)** so the page accepts drag-and-drop.
4. Click **Open Extension Folder** in Flume, then drag the **`Flume Extension`** folder into that browser tab.
5. Pin the **Flume Download Manager** icon to your browser toolbar.

> **From Source (Developers):** You can also click **Load unpacked** on `chrome://extensions` and select `BrowserExtensions/chrome-mv3/` from the cloned repository.

**How it connects:**
- When **Flume.app** is running, the extension sends download payloads (including `Cookie`, `Referer`, and `User-Agent` headers) to Flume's local IPC server (`http://127.0.0.1:49152`).
- If Flume is not running, the extension falls back to `flume://download?...` to launch Flume automatically.
- Use the extension popup to check connection status (`Connected` / `Flume Offline`) and toggle **Intercept browser downloads** on/off.

> Safari Web Extension is not yet included.

---

## Video Engine Setup (`yt-dlp` + `ffmpeg`)

No Homebrew or manual Terminal installation is required. For MSE/DASH social video sites (such as YouTube, Instagram, or TikTok):

- Flume automatically downloads `yt-dlp_macos` (from `yt-dlp/yt-dlp` GitHub Releases) and a static `ffmpeg` binary (from `eugeneware/ffmpeg-static` GitHub Releases for `arm64`/`x64`) into `~/Library/Application Support/Flume/bin/` on first page-video download.
- You can also install or update them anytime via **Flume → Settings (`⌘,`) → Browser → Video Downloads → Install / Update**.

---

## Usage

### Adding Downloads

- **Manual URL (`⌘N`):** Press `⌘N` or click **+** in the toolbar, paste an HTTP/HTTPS URL, and Flume automatically probes the filename, file size, and `206` resumability before starting.
- **Drag and Drop:** Drag any HTTP/HTTPS URL directly onto the Flume window to open the **Add Download** sheet pre-filled.
- **Menu Bar:** Click the Flume icon in the macOS menu bar and select **Add URL**, or monitor active transfers and click **Pause All** / **Resume All**.
- **Browser Extension:**
  - Click any downloadable link to hand it off automatically (when interception is enabled).
  - Right-click any link, video, or audio element → **Download with Flume**.
  - Hover over an embedded HTML5 video player and click the **"Download with Flume"** pill.
- **URL Scheme:** Other tools or scripts can trigger Flume via `flume://download?url=<encoded-url>&filename=<optional>&referer=<optional>`.

### Keyboard Shortcuts & Table Actions

| Shortcut / Action | Description |
| --- | --- |
| `⌘N` | Open **Add Download** sheet |
| `Space` (or double-click row) | Pause or resume selected download(s) |
| `⌘I` | Toggle trailing **Inspector** (segment progress, speed, URL, metadata, SHA-256) |
| `Delete` (`⌫`) | Remove selected item(s) from Flume and delete incomplete staging files (completed files on disk are kept) |
| `⌘,` | Open **Settings** |
| Right-click row | Context menu: **Pause**, **Resume**, **Reveal in Finder** (completed), **Copy URL**, **Delete** |

### Automatic Category Subfolders

When **Organize downloads into category subfolders** is enabled (default), Flume routes files into subfolders under your chosen download directory (defaults to `~/Downloads`):

| Category | Matched Extensions |
| --- | --- |
| **Archives** | `zip`, `tar`, `gz`, `tgz`, `bz2`, `xz`, `7z`, `rar` |
| **Disk Images** | `dmg`, `iso`, `img`, `pkg` |
| **Documents** | `pdf`, `doc`, `docx`, `xls`, `xlsx`, `ppt`, `pptx`, `txt`, `md`, `csv`, `epub` |
| **Media** | `mp4`, `mov`, `mkv`, `avi`, `webm`, `m3u8`, `ts`, `m4s`, `mp3`, `m4a`, `flac`, `wav`, `aac`, `png`, `jpg`, `jpeg`, `webp` |
| **Other** | All other file extensions |

### Settings (`⌘,`)

- **General:** Choose default download folder (with **Reset** back to `~/Downloads`), toggle category subfolder routing, and toggle completion notifications.
- **Connections:** Configure **Max concurrent downloads** (`1–8`, default `3`) and **Connections per download** (`1–16`, default `4`).
- **Network:** Set a global bandwidth limit (`Unlimited`, `512 KB/s`, `1 MB/s`, `5 MB/s`, `10 MB/s`, or a custom `KB/s` value).
- **Browser:** Enable/disable the local IPC server, configure loopback port (default `49152`), toggle **Auto-start browser downloads without Add dialog**, and install/update the `yt-dlp + ffmpeg` video engine.

### Verifying File Checksums (SHA-256)

1. Select a completed download and press `⌘I` to open the **Inspector**.
2. Paste the expected SHA-256 hex digest into the checksum verification field to compute a streaming SHA-256 hash and confirm a match or mismatch.

---

## Local Data & Privacy

- **History & Staging:** Download history is stored at `~/Library/Application Support/Flume/history.json`; in-progress segments and resume manifests live in `.flumepart/` staging folders until assembly completes.
- **Header Sanitization:** Sensitive `Cookie` and `Authorization` headers passed by the browser extension are stripped from `history.json` once a download reaches `.completed`.

---

## Project Layout

```text
Flume/
├── App/            # AppState (@MainActor @Observable)
├── Core/
│   ├── Engine/     # DownloadCoordinator actor, SegmentWorker, HLSDownloadWorker, YTDLPWorker, SpeedLimiter
│   ├── Integration/# BrowserHandoff, LocalIPCServer (127.0.0.1:49152)
│   ├── Media/      # HLSPlaylistParser, ThreadsExtractor, VideoEngineManager
│   ├── Models/     # Sendable domain models (DownloadItem, SegmentState, DownloadCategory)
│   ├── Network/    # HTTPProber, RetryPolicy
│   └── Storage/    # ResumeStore, HistoryStore, CategoryRouter, SettingsStore, ChecksumVerifier
├── Features/       # MainWindow, Inspector, AddDownload, MenuBar, Settings
├── Shared/         # DownloadFormatters, FlumeLog (os.Logger), CompletionNotifier
└── FlumeApp.swift
BrowserExtensions/
└── chrome-mv3/     # Manifest V3 Chrome/Chromium extension
FlumeTests/         # Swift Testing unit & integration suite + MockHTTPServer harness
FlumeUITests/       # UI smoke tests
```

---

## Development & Verification

Run the baseline Debug build and `FlumeTests` suite (uses an offline `Network.NWListener` mock HTTP server in `FlumeTests/Harness/MockHTTPServer.swift`):

```bash
bash scripts/init.sh
```

Run the UI smoke test separately:

```bash
xcodebuild test -project Flume.xcodeproj -scheme Flume -destination 'platform=macOS' -only-testing:FlumeUITests/FlumeUITests/testMainWindowAndAddSheetSmoke
```

### Packaging & Releases (Maintainers)

Use `scripts/package-dmg.sh` to run `FlumeTests`, build a Universal (`arm64` + `x86_64`) `Release` binary, apply ad-hoc signing (`codesign --sign -`), and generate a compressed `.dmg` with a `.sha256` checksum in `dist/`:

```bash
# Build Universal .dmg + .sha256 locally
bash scripts/package-dmg.sh --version 1.0.0

# Build and publish to GitHub Releases via gh CLI (or add --draft for a draft release)
bash scripts/package-dmg.sh --version 1.0.0 --release
```

Available flags: `--version <ver>`, `--output <dir>`, `--skip-tests`, `--release`, `--draft`, and `-h` / `--help`.

---

## Documentation

- [docs/PRODUCT.md](docs/PRODUCT.md) — Product scope and non-goals
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — Module boundaries and Swift Concurrency model
- [docs/DESIGN.md](docs/DESIGN.md) — Native macOS SwiftUI design system
- [docs/RELIABILITY.md](docs/RELIABILITY.md) — Logging, crash-safe resume, and test harness rules
- [docs/TECH_DEBT.md](docs/TECH_DEBT.md) — Known limitations, trade-offs, and maintenance register

---

## License

Flume is released under the [MIT License](LICENSE).
