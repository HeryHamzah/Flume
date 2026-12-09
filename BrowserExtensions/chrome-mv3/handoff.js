const params = new URLSearchParams(window.location.search);
const schemeUrl = params.get("scheme") || "";
const targetUrl = params.get("target") || "";
const filename = params.get("filename") || "";
const kind = params.get("kind") || "direct";
const port = Number(params.get("port")) || 49152;

const pill = document.getElementById("status-pill");
const title = document.getElementById("title");
const subtitle = document.getElementById("subtitle");
const targetEl = document.getElementById("target-url");
const actions = document.getElementById("actions");
const retryBtn = document.getElementById("retry-btn");
const chromeDownloadBtn = document.getElementById("chrome-download-btn");

targetEl.textContent = targetUrl || schemeUrl;

if (kind !== "page" && /^https?:/i.test(targetUrl)) {
  chromeDownloadBtn.hidden = false;
}

async function isRillportRunning() {
  const controller = new AbortController();
  const timeoutId = setTimeout(() => controller.abort(), 450);
  try {
    const resp = await fetch(`http://127.0.0.1:${port}/health`, { signal: controller.signal });
    return resp.ok;
  } catch {
    return false;
  } finally {
    clearTimeout(timeoutId);
  }
}

function showMissingState() {
  document.title = "Rillport.app Not Detected";
  pill.textContent = "Not Detected";
  pill.className = "pill missing";
  title.textContent = "Rillport.app is not running or not installed";
  subtitle.textContent =
    "If you haven't installed Rillport yet, download the latest macOS release below. If it's already installed, open Rillport.app once and try again.";
  actions.hidden = false;
}

function showReadyAndClose() {
  document.title = "Rillport Opened";
  pill.textContent = "Connected";
  pill.className = "pill ready";
  title.textContent = "Rillport is open";
  subtitle.textContent = "Handed off to Rillport.app. You can close this tab.";
  actions.hidden = true;
  setTimeout(() => window.close(), 600);
}

let pollTimer = null;

function launchAndPoll() {
  actions.hidden = true;
  document.title = "Opening Rillport…";
  pill.textContent = "Launching";
  pill.className = "pill launching";
  title.textContent = "Opening Rillport…";
  subtitle.textContent = "Waiting for Rillport.app to launch and accept your download.";

  if (schemeUrl.startsWith("rillport://")) {
    window.location.href = schemeUrl;
  }

  if (pollTimer) clearInterval(pollTimer);
  let attempts = 0;
  const maxAttempts = 7; // ~3.5s total

  pollTimer = setInterval(async () => {
    attempts += 1;
    if (await isRillportRunning()) {
      clearInterval(pollTimer);
      pollTimer = null;
      showReadyAndClose();
      return;
    }
    if (attempts >= maxAttempts) {
      clearInterval(pollTimer);
      pollTimer = null;
      showMissingState();
    }
  }, 500);
}

retryBtn.addEventListener("click", () => {
  launchAndPoll();
});

chromeDownloadBtn.addEventListener("click", async () => {
  if (!/^https?:/i.test(targetUrl)) return;
  chromeDownloadBtn.disabled = true;
  chromeDownloadBtn.textContent = "Starting download in Chrome…";
  try {
    await chrome.downloads.download({
      url: targetUrl,
      filename: filename || undefined
    });
    window.close();
  } catch {
    chromeDownloadBtn.disabled = false;
    chromeDownloadBtn.textContent = "Download in Chrome Instead";
  }
});

launchAndPoll();
