# Reliability, Observability & Test Harness — Rillport

## Structured Logging (`os.Logger`)

- Subsystem: `"com.rillport.app"`
- Categories: `"engine"`, `"network"`, `"storage"`, `"ui"`
- Log significant lifecycle transitions (`info`), byte-range/retry events (`debug`), recoverable anomalies like server ignoring `Range` (`notice`/`warning`), and unrecoverable failures (`error`).
- Never log sensitive query tokens or auth headers in full (`privacy: .private` or redacted URLs).

## Crash-Safe Resume Rules

1. **Atomic Manifest Writes:** Write updated segment offsets to `manifest.json.tmp` and atomically replace `manifest.json`.
2. **Remote Validator Check:** Before resuming a paused/interrupted download, send `HEAD` / conditional `GET` and verify `ETag` or `Last-Modified` + `Content-Length` match the manifest. If mismatched, warn and restart cleanly instead of corrupting the file.
3. **Staging Isolation:** Never write partial bytes directly to the user's final filename until full assembly and byte-count verification succeed.

## Deterministic Local Mock HTTP Test Harness (`RillportTests/Harness/`)

Downloader engines must NEVER rely solely on public internet URLs for tests. Implement a local test server (using `Network.NWListener` or an isolated `URLProtocol` test harness) supporting:

1. **Full Range Support (`206 Partial Content`):** Serves deterministic byte payloads (`Data` generated from seeded patterns) and validates `Range: bytes=start-end` headers.
2. **Non-Range Fallback (`200 OK` without `Accept-Ranges`):** Verifies graceful single-stream fallback.
3. **Simulated Network Faults:**
   - Mid-stream connection drop after $K$ bytes (verifies resume & retry without duplicate/missing bytes).
   - `ETag` change between pause and resume (verifies corruption guard).
   - Artificial per-chunk latency (verifies speed throttling and cancellation responsiveness).
4. **Byte-Exact Verification:** Tests verify SHA-256 of the assembled output file matches the server's source payload 100%.
