# Technical Debt, Trade-Offs & Maintenance Register — Flume

Dokumen ini mencatat seluruh **cons**, **technical debt**, **asumsi rapuh**, dan **batasan arsitektur** yang ada hingga saat ini (`F001`–`F009` + Auto-Managed Video Engine) agar mudah dipantau, diperbaiki, dan di-maintain di iterasi berikutnya.

---

## 1. High-Priority Maintenance Risks (Bergantung pada Pihak Ketiga / DOM)

### 1.1 Threads Extractor (`ThreadsExtractor`)
- **Lokasi:** [Flume/Core/Media/ThreadsExtractor.swift](file:///Users/heryhamzah/MyProjects/Flume/Flume/Core/Media/ThreadsExtractor.swift)
- **Masalah:** `yt-dlp` belum mendukung `threads.com` / `threads.net`, sehingga Flume mengandalkan parsing SSR HTML (`"code":"<shortcode>"` diikuti `"video_versions":[...]`) dengan header navigasi (`Sec-Fetch-Mode: navigate`).
- **Risiko:** Jika Meta mengubah struktur JSON SSR, memindahkan data video sepenuhnya ke GraphQL client-only, atau mewajibkan login/rate-limit ketat, ekstraksi Threads akan gagal (`ThreadsExtractorError.videoNotFound`).
- **Rencana Perbaikan:**
  - Pantau update `yt-dlp` secara berkala (jika `yt-dlp` kelak menambah extractor Threads resmi, pindahkan ke `YTDLPWorker`).
  - Sebagai fallback tambahan, `content.js` bisa membaca `video_versions` langsung dari Relay/React store di DOM tab Chrome yang sudah ter-render.

### 1.2 Chrome Extension DOM & Feed Selectors (`content.js`)
- **Lokasi:** [BrowserExtensions/chrome-mv3/content.js](file:///Users/heryhamzah/MyProjects/Flume/BrowserExtensions/chrome-mv3/content.js)
- **Masalah:** `resolveVideoPageURL` mengandalkan selector DOM spesifik platform (`#movie_player`, `ytd-watch-flexy`, `ytd-rich-item-renderer`, `data-e2e="recommend-list-item-container"`, `id^="xgwrapper-"`, serta pola path `/post/`, `/p/`, `/reel/`, `/reels/`, `/video/`).
- **Risiko:** Perubahan markup/atribut UI oleh YouTube, Instagram, Threads, atau TikTok dapat membuat tombol **"↓ Download with Flume"** gagal menemukan URL postingan spesifik dan jatuh ke URL root feed.
- **Rencana Perbaikan:**
  - Pisahkan adapter per-platform (`youtube.js`, `instagram.js`, `threads.js`, `tiktok.js`) agar mudah diuji & diperbarui per situs.
  - Tambahkan validasi di `content.js` agar URL homepage bare (`instagram.com/`, `tiktok.com/id-ID/`, `threads.com/`) menampilkan pesan peringatan alih-alih mengirim URL invalid ke `Flume.app`.

### 1.3 Anti-Bot, Private Content & Slideshow (TikTok / Instagram / YouTube)
- **Lokasi:** [Flume/Core/Engine/YTDLPWorker.swift](file:///Users/heryhamzah/MyProjects/Flume/Flume/Core/Engine/YTDLPWorker.swift)
- **Masalah:**
  - Untuk YouTube (`youtube.com`, `youtu.be`), `YTDLPWorker` sengaja **tidak** mengirim header `Cookie` / `User-Agent` Chrome karena memaksa `yt-dlp` memakai `web` client tanpa JS runtime dan gagal memuat format. Akibatnya, video YouTube private/members-only yang butuh login belum didukung.
  - TikTok mode slide foto (`/photo/...`), TikTok Live, dan request yang terkena rate-limit/CAPTCHA (`msToken`) dapat ditolak oleh `yt-dlp`.
- **Rencana Perbaikan:**
  - Pertimbangkan dukungan JS runtime ringan (atau `--cookies-from-browser` / Netscape cookie dengan `PO Token`) jika ingin mendukung video YouTube private/age-restricted.

---

## 2. Security & Distribution Trade-Offs

### 2.1 Non-Sandbox Mode & Distribusi DMG
- **Lokasi:** [Flume.xcodeproj/project.pbxproj](file:///Users/heryhamzah/MyProjects/Flume/Flume.xcodeproj/project.pbxproj) (`ENABLE_APP_SANDBOX = NO`)
- **Masalah:** App Sandbox dimatikan agar `Flume.app` dapat mengeksekusi binary `yt-dlp` dan `ffmpeg` di `Application Support/Flume/bin/`.
- **Dampak:**
  - Tidak dapat didistribusikan melalui **Mac App Store**.
  - Rilis publik wajib ditandatangani dengan **Apple Developer ID** dan melewati **Apple Notarization** agar tidak diblokir Gatekeeper di Mac pengguna awam.

### 2.2 Verifikasi Binary Video Engine (`VideoEngineManager`)
- **Lokasi:** [Flume/Core/Media/VideoEngineManager.swift](file:///Users/heryhamzah/MyProjects/Flume/Flume/Core/Media/VideoEngineManager.swift)
- **Masalah:** `VideoEngineManager` mengunduh `yt-dlp_macos` dan `ffmpeg` static binary dari GitHub Releases (`yt-dlp/yt-dlp` dan `eugeneware/ffmpeg-static`) hanya dengan pengecekan HTTP 2xx dan ukuran > 100 KB — belum memverifikasi SHA-256 checksum / signature.
- **Rencana Perbaikan:** Ambil file `SHA2-256SUMS` resmi dari release `yt-dlp` sebelum memindahkan binary ke `bin/`, serta tampilkan progress bar unduhan engine pada pemakaian pertama.

### 2.3 Localhost IPC Authentication (`LocalIPCServer`)
- **Lokasi:** [Flume/Core/Integration/LocalIPCServer.swift](file:///Users/heryhamzah/MyProjects/Flume/Flume/Core/Integration/LocalIPCServer.swift)
- **Masalah:** Server IPC di `127.0.0.1:49152` saat ini menggunakan `Access-Control-Allow-Origin: *` tanpa bearer token atau validasi `Origin: chrome-extension://...`.
- **Mitigasi Saat Ini:** `autoStartBrowserDownloads` default bernilai `false`, sehingga setiap request `POST /v1/download` tetap membuka dialog konfirmasi `AddDownloadSheet`.
- **Rencana Perbaikan:** Terapkan shared secret token (disalin otomatis / paired saat setup extension) atau perketat CORS hanya untuk `chrome-extension://` bila `autoStartBrowserDownloads` diaktifkan.

### 2.4 Plaintext Cookies di Staging / `cookies.txt`
- **Lokasi:** [Flume/Core/Storage/ResumeStore.swift](file:///Users/heryhamzah/MyProjects/Flume/Flume/Core/Storage/ResumeStore.swift), [Flume/Core/Engine/YTDLPWorker.swift](file:///Users/heryhamzah/MyProjects/Flume/Flume/Core/Engine/YTDLPWorker.swift)
- **Masalah:**
  - `DownloadItem.sanitizedForHistory()` menghapus `Cookie` dan `Authorization` dari `history.json` setelah `.completed`, tetapi selama status `queued`/`paused`/`failed`, header masih tersimpan di `manifest.json` / `history.json`.
  - Jika `YTDLPWorker` gagal atau dibatalkan, file sementara `cookies.txt` di folder staging tetap ada sampai item download dihapus.
- **Rencana Perbaikan:** Hapus `cookies.txt` di blok `defer` setelah proses `yt-dlp` selesai/gagal, dan pertimbangkan enkripsi/Keychain atau TTL untuk header sensitif di `ResumeStore`.

---

## 3. Media Compatibility, Engine & UX Gaps

### 3.1 Kompatibilitas Codec QuickTime (VP9 / AV1 / Opus)
- **Lokasi:** [Flume/Core/Engine/YTDLPWorker.swift](file:///Users/heryhamzah/MyProjects/Flume/Flume/Core/Engine/YTDLPWorker.swift)
- **Masalah:** Beberapa video Instagram/YouTube hanya menyediakan VP9/AV1 pada resolusi tertingginya, sehingga hasil `.mp4` lancar di VLC/IINA tetapi memicu peringatan kompatibilitas di **QuickTime Player**.
- **Rencana Perbaikan:** Tambahkan opsi di Settings (*"Ensure QuickTime Compatibility"*) memakai `-S "vcodec:h264,acodec:aac"` atau auto-transcode hardware macOS (`h264_videotoolbox` + `aac`) via `ffmpeg`.

### 3.2 Batasan `YTDLPWorker` & `HLSDownloadWorker`
- **Lokasi:** [Flume/Core/Engine/YTDLPWorker.swift](file:///Users/heryhamzah/MyProjects/Flume/Flume/Core/Engine/YTDLPWorker.swift), [Flume/Core/Engine/HLSDownloadWorker.swift](file:///Users/heryhamzah/MyProjects/Flume/Flume/Core/Engine/HLSDownloadWorker.swift), [Flume/Core/Media/HLSPlaylistParser.swift](file:///Users/heryhamzah/MyProjects/Flume/Flume/Core/Media/HLSPlaylistParser.swift)
- **Masalah:**
  - `YTDLPWorker` belum mendukung pause/resume (hanya cancel/restart dari awal) dan belum menerapkan `SpeedLimiter` Flume.
  - `HLSPlaylistParser` / `HLSDownloadWorker` belum mendukung stream terenkripsi (`#EXT-X-KEY`), live stream (tanpa `#EXT-X-ENDLIST`), atau separate audio track (`#EXT-X-MEDIA:TYPE=AUDIO`).
  - `HLSDownloadWorker.downloadSegment` memuat 1 segmen penuh ke memory (`session.data(for:)`) sebelum menulis ke disk.

### 3.3 Cakupan Browser & UI Tests
- **Lokasi:** `BrowserExtensions/`, `FlumeUITests/`
- **Masalah:**
  - Baru mendukung Chrome/Chromium (MV3); **Safari Web Extension** belum dibuat.
  - `FlumeUITests` belum mencakup flow F009 (tab *Browser* di `SettingsView`, HLS variant picker di `AddDownloadSheet`, dan mode `.page`).
