const DEFAULT_IPC_PORT = 49152;

async function getSettings() {
  return chrome.storage.local.get({
    interceptDownloads: true,
    ipcPort: DEFAULT_IPC_PORT
  });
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

async function sendToRillport({ url, filename, pageUrl, kind, allowSchemeFallback = true }) {
  const { ipcPort } = await getSettings();
  const headers = await buildHeadersForURL(url, pageUrl);
  const payload = {
    url,
    filename: filename || null,
    headers,
    sourcePageURL: pageUrl || null,
    kind: kind || "direct"
  };

  const controller = new AbortController();
  const timeoutId = setTimeout(() => controller.abort(), 1200);
  try {
    const resp = await fetch(`http://127.0.0.1:${ipcPort}/v1/download`, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "X-Rillport-Extension": "1"
      },
      body: JSON.stringify(payload),
      signal: controller.signal
    });
    if (resp.ok) {
      return { ok: true, via: "ipc" };
    }
  } catch {
    // Fall back to rillport:// URL scheme only when explicitly allowed (manual user actions).
  } finally {
    clearTimeout(timeoutId);
  }

  if (!allowSchemeFallback) {
    return { ok: false, via: "ipc-unavailable" };
  }

  const params = new URLSearchParams({ url });
  if (filename) params.set("filename", filename);
  if (headers["Referer"]) params.set("referer", headers["Referer"]);
  if (pageUrl) params.set("pageUrl", pageUrl);
  if (kind) params.set("kind", kind);
  const schemeUrl = `rillport://download?${params.toString()}`;
  const handoffParams = new URLSearchParams({
    scheme: schemeUrl,
    target: url,
    kind: kind || "direct",
    port: String(ipcPort)
  });
  if (filename) handoffParams.set("filename", filename);
  const handoffUrl = chrome.runtime.getURL(`handoff.html?${handoffParams.toString()}`);

  try {
    await chrome.tabs.create({ url: handoffUrl, active: true });
    return { ok: true, via: "scheme" };
  } catch (err) {
    return { ok: false, error: String(err) };
  }
}

chrome.runtime.onInstalled.addListener(() => {
  chrome.contextMenus.create({
    id: "rillport-download-target",
    title: "Download with Rillport",
    contexts: ["link", "video", "audio"]
  });
});

chrome.contextMenus.onClicked.addListener(async (info, tab) => {
  if (info.menuItemId !== "rillport-download-target") return;
  const targetUrl = info.linkUrl || info.srcUrl;
  if (!targetUrl || !/^https?:/i.test(targetUrl)) return;
  await sendToRillport({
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

    const result = await sendToRillport({
      url: targetUrl,
      filename: item.filename || null,
      pageUrl: item.referrer || null,
      allowSchemeFallback: false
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

chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  if (message.type === "SEND_TO_RILLPORT") {
    sendToRillport(message.payload).then(sendResponse);
    return true;
  }
  return false;
});
