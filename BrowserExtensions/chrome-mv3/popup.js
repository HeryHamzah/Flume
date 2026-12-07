const DEFAULT_IPC_PORT = 49152;

async function checkFlumeHealth(port) {
  const badge = document.getElementById("status-badge");
  try {
    const resp = await fetch(`http://127.0.0.1:${port}/health`);
    if (resp.ok) {
      badge.textContent = "Connected";
      badge.className = "badge online";
      return;
    }
  } catch {
    // Offline fallback below.
  }
  badge.textContent = "App Closed (flume://)";
  badge.className = "badge offline";
}

function formatBytes(bytes) {
  if (!bytes || bytes <= 0) return null;
  if (bytes >= 1024 * 1024 * 1024) return `${(bytes / (1024 * 1024 * 1024)).toFixed(2)} GB`;
  if (bytes >= 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
  return `${Math.round(bytes / 1024)} KB`;
}

function createFlumeGlyph() {
  const svgNS = "http://www.w3.org/2000/svg";
  const svg = document.createElementNS(svgNS, "svg");
  svg.setAttribute("viewBox", "216 200 598 598");
  svg.setAttribute("fill", "currentColor");
  svg.setAttribute("aria-hidden", "true");

  const upper = document.createElementNS(svgNS, "path");
  upper.setAttribute(
    "d",
    "M 708 220 A 54 54 0 0 1 708 328 L 484 328 A 108 108 0 0 0 376 436 L 376 492 A 54 54 0 0 1 268 492 L 268 436 A 216 216 0 0 1 484 220 Z"
  );
  const lower = document.createElementNS(svgNS, "path");
  lower.setAttribute("opacity", "0.88");
  lower.setAttribute(
    "d",
    "M 692 416 A 54 54 0 0 1 692 524 L 616 524 A 56 56 0 0 0 560 580 L 560 624 L 612 624 A 24 24 0 0 1 629 665 L 523 771 A 24 24 0 0 1 489 771 L 383 665 A 24 24 0 0 1 400 624 L 452 624 L 452 580 A 164 164 0 0 1 616 416 Z"
  );
  svg.appendChild(upper);
  svg.appendChild(lower);
  return svg;
}

function renderMediaList(media, pageUrl) {
  const list = document.getElementById("media-list");
  const count = document.getElementById("media-count");
  const empty = document.getElementById("empty-state");

  list.innerHTML = "";
  count.textContent = String(media.length);
  empty.style.display = media.length === 0 ? "block" : "none";

  for (const item of media) {
    const li = document.createElement("li");
    li.className = "media-item";

    const meta = document.createElement("div");
    meta.className = "media-meta";

    const name = document.createElement("div");
    name.className = "media-name";
    name.textContent = item.filename;
    name.title = item.url;

    const kind = document.createElement("div");
    kind.className = "media-kind";
    const sizeLabel = formatBytes(item.sizeBytes);
    kind.textContent = sizeLabel ? `${item.kind} • ${sizeLabel}` : item.kind;

    meta.appendChild(name);
    meta.appendChild(kind);

    const btn = document.createElement("button");
    btn.className = "download-btn";
    btn.appendChild(createFlumeGlyph());
    const btnText = document.createElement("span");
    btnText.textContent = "Download";
    btn.appendChild(btnText);
    btn.addEventListener("click", async () => {
      btn.disabled = true;
      btnText.textContent = "Sent";
      await chrome.runtime.sendMessage({
        type: "SEND_TO_FLUME",
        payload: {
          url: item.url,
          filename: item.filename,
          pageUrl
        }
      });
    });

    li.appendChild(meta);
    li.appendChild(btn);
    list.appendChild(li);
  }
}

document.addEventListener("DOMContentLoaded", async () => {
  const settings = await chrome.storage.local.get({
    interceptDownloads: true,
    ipcPort: DEFAULT_IPC_PORT
  });

  const toggle = document.getElementById("intercept-toggle");
  toggle.checked = settings.interceptDownloads;
  toggle.addEventListener("change", () => {
    chrome.storage.local.set({ interceptDownloads: toggle.checked });
  });

  void checkFlumeHealth(settings.ipcPort);

  const [activeTab] = await chrome.tabs.query({ active: true, currentWindow: true });
  if (!activeTab) return;

  const response = await chrome.runtime.sendMessage({
    type: "GET_TAB_MEDIA",
    tabId: activeTab.id
  });
  renderMediaList(response?.media || [], activeTab.url || null);
});
