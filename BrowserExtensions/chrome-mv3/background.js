const DEFAULT_IPC_PORT = 49152;
const MAX_MEDIA_PER_TAB = 40;

// Persist detected media streams in chrome.storage.session so MV3 service worker restarts don't wipe them.
async function getTabMedia(tabId) {
  const key = `media_${tabId}`;
  const stored = await chrome.storage.session.get({ [key]: [] });
  return stored[key] || [];
}

async function setTabMedia(tabId, items) {
  const key = `media_${tabId}`;
  await chrome.storage.session.set({ [key]: items });
}

async function clearTabMedia(tabId) {
  await chrome.storage.session.remove(`media_${tabId}`);
}

async function getSettings() {
  const stored = await chrome.storage.local.get({
    interceptDownloads: true,
    ipcPort: DEFAULT_IPC_PORT
  });
  return stored;
}

async function buildHeadersForURL(targetUrl, pageUrl) {
  const headers = {};
  try {
    const cookies = await chrome.cookies.getAll({ url: targetUrl });
    if (cookies && cookies.length > 0) {
      headers["Cookie"] = cookies.map((c) => `${c.name}=${c.value}`).join("; ");
    }
  } catch {
    // Ignore cookie access errors on restricted schemes.
  }
  if (pageUrl && /^https?:/i.test(pageUrl)) {
    headers["Referer"] = pageUrl;
  }
  if (navigator.userAgent) {
    headers["User-Agent"] = navigator.userAgent;
  }
  return headers;
}

async function sendToFlume({ url, filename, pageUrl, kind }) {
  const { ipcPort } = await getSettings();
  const headers = await buildHeadersForURL(url, pageUrl);
  const payload = {
    url,
    filename: filename || null,
    headers,
    sourcePageURL: pageUrl || null,
    kind: kind || "direct"
  };

  try {
    const resp = await fetch(`http://127.0.0.1:${ipcPort}/v1/download`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(payload)
    });
    if (resp.ok) {
      return { ok: true, via: "ipc" };
    }
  } catch {
    // Fall back to flume:// URL scheme when Flume.app is closed.
  }

  const params = new URLSearchParams({ url });
  if (filename) params.set("filename", filename);
  if (headers["Referer"]) params.set("referer", headers["Referer"]);
  if (pageUrl) params.set("pageUrl", pageUrl);
  if (kind) params.set("kind", kind);
  const schemeUrl = `flume://download?${params.toString()}`;

  try {
    await chrome.tabs.create({ url: schemeUrl, active: false });
    return { ok: true, via: "scheme" };
  } catch (err) {
    return { ok: false, error: String(err) };
  }
}

function normalizeMediaKey(rawUrl) {
  try {
    const parsed = new URL(rawUrl);
    for (const param of ["bytestart", "byteend", "range", "sq", "rn", "rbuf"]) {
      parsed.searchParams.delete(param);
    }
    return `${parsed.origin}${parsed.pathname}?${parsed.searchParams.toString()}`;
  } catch {
    return rawUrl.split("?")[0];
  }
}

function parseMediaSizeBytes(headers) {
  const contentRange = headers.find((h) => h.name.toLowerCase() === "content-range")?.value;
  if (contentRange) {
    const slashIdx = contentRange.lastIndexOf("/");
    if (slashIdx !== -1) {
      const total = Number(contentRange.slice(slashIdx + 1).trim());
      if (Number.isFinite(total) && total > 0) return total;
    }
  }
  const contentLength = headers.find((h) => h.name.toLowerCase() === "content-length")?.value;
  if (contentLength) {
    const len = Number(contentLength.trim());
    if (Number.isFinite(len) && len > 0) return len;
  }
  return null;
}

function stripRangeParams(rawUrl) {
  try {
    const parsed = new URL(rawUrl);
    const hadRange = parsed.searchParams.has("bytestart") || parsed.searchParams.has("byteend");
    if (!hadRange) return rawUrl;
    parsed.searchParams.delete("bytestart");
    parsed.searchParams.delete("byteend");
    return parsed.toString();
  } catch {
    return rawUrl;
  }
}
function inferMediaKind(url, contentType) {
  const lowerUrl = url.toLowerCase().split("?")[0];
  const ct = (contentType || "").toLowerCase();
  if (lowerUrl.endsWith(".m3u8") || ct.includes("mpegurl")) {
    return "HLS";
  }
  if (lowerUrl.endsWith(".mp4") || lowerUrl.endsWith(".m4v") || ct.includes("video/mp4")) {
    return "MP4";
  }
  if (lowerUrl.endsWith(".webm") || ct.includes("video/webm")) {
    return "WebM";
  }
  if (lowerUrl.endsWith(".mov") || ct.includes("video/quicktime")) {
    return "MOV";
  }
  return null;
}

function filenameFromURL(url, kind) {
  try {
    const parsed = new URL(url);
    const last = parsed.pathname.split("/").filter(Boolean).pop();
    if (last) return decodeURIComponent(last);
  } catch {
    // Fallback below.
  }
  return kind === "HLS" ? "stream.m3u8" : `video.${kind.toLowerCase()}`;
}

async function updateBadge(tabId) {
  if (tabId < 0) return;
  const items = await getTabMedia(tabId);
  const text = items.length > 0 ? String(items.length) : "";
  chrome.action.setBadgeText({ tabId, text });
  chrome.action.setBadgeBackgroundColor({ tabId, color: "#0A84FF" });
}

chrome.runtime.onInstalled.addListener(() => {
  chrome.contextMenus.create({
    id: "flume-download-target",
    title: "Download with Flume",
    contexts: ["link", "video", "audio"]
  });
});

chrome.contextMenus.onClicked.addListener(async (info, tab) => {
  if (info.menuItemId !== "flume-download-target") return;
  const targetUrl = info.linkUrl || info.srcUrl;
  if (!targetUrl || !/^https?:/i.test(targetUrl)) return;
  await sendToFlume({
    url: targetUrl,
    filename: null,
    pageUrl: tab?.url || info.pageUrl || null
  });
});

chrome.downloads.onDeterminingFilename.addListener((item, suggest) => {
  const targetUrl = item.finalUrl || item.url;
  if (!/^https?:/i.test(targetUrl)) {
    suggest();
    return;
  }

  getSettings().then(async ({ interceptDownloads }) => {
    if (!interceptDownloads) {
      suggest();
      return;
    }

    const result = await sendToFlume({
      url: targetUrl,
      filename: item.filename || null,
      pageUrl: item.referrer || null
    });

    if (result.ok) {
      chrome.downloads.cancel(item.id, () => {
        void chrome.runtime.lastError;
        chrome.downloads.erase({ id: item.id });
      });
    } else {
      suggest();
    }
  });

  return true;
});

chrome.webRequest.onResponseStarted.addListener(
  async (details) => {
    if (details.tabId < 0 || !/^https?:/i.test(details.url)) return;
    const headers = details.responseHeaders || [];
    const contentTypeHeader = headers.find((h) => h.name.toLowerCase() === "content-type");
    const kind = inferMediaKind(details.url, contentTypeHeader?.value);
    if (!kind) return;

    const sizeBytes = parseMediaSizeBytes(headers);
    const isDashChunk = /[?&](bytestart|byteend|range)=/i.test(details.url);
    if (kind !== "HLS" && (isDashChunk || (sizeBytes !== null && sizeBytes < 300 * 1024))) {
      return;
    }

    const cleanUrl = stripRangeParams(details.url);
    const dedupKey = normalizeMediaKey(cleanUrl);
    const existing = await getTabMedia(details.tabId);
    if (existing.some((entry) => (entry.dedupKey || normalizeMediaKey(entry.url)) === dedupKey)) {
      return;
    }

    const entry = {
      url: cleanUrl,
      dedupKey,
      kind,
      sizeBytes,
      filename: filenameFromURL(cleanUrl, kind),
      detectedAt: Date.now()
    };
    const updated = [entry, ...existing].slice(0, MAX_MEDIA_PER_TAB);
    await setTabMedia(details.tabId, updated);
    await updateBadge(details.tabId);
  },
  { urls: ["<all_urls>"] },
  ["responseHeaders"]
);

chrome.tabs.onRemoved.addListener((tabId) => {
  void clearTabMedia(tabId);
});

chrome.tabs.onUpdated.addListener((tabId, changeInfo) => {
  if (changeInfo.status === "loading" && changeInfo.url) {
    void clearTabMedia(tabId).then(() => updateBadge(tabId));
  }
});

chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  if (message.type === "GET_TAB_MEDIA") {
    const targetTabId = message.tabId ?? sender?.tab?.id;
    if (targetTabId == null) {
      sendResponse({ media: [] });
      return false;
    }
    getTabMedia(targetTabId).then((media) => sendResponse({ media }));
    return true;
  }
  if (message.type === "SEND_TO_FLUME") {
    sendToFlume(message.payload).then(sendResponse);
    return true;
  }
  return false;
});
