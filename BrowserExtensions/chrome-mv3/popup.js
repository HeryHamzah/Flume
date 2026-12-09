const DEFAULT_IPC_PORT = 49152;
let isRillportOnline = false;

function updateOfflineNote(interceptEnabled) {
  const note = document.getElementById("offline-note");
  if (!note) return;
  note.hidden = isRillportOnline || !interceptEnabled;
}

async function checkRillportHealth(port, interceptEnabled) {
  const badge = document.getElementById("status-badge");
  const controller = new AbortController();
  const timeoutId = setTimeout(() => controller.abort(), 1200);
  try {
    const resp = await fetch(`http://127.0.0.1:${port}/health`, { signal: controller.signal });
    if (resp.ok) {
      isRillportOnline = true;
      badge.textContent = "Connected";
      badge.className = "badge online";
      updateOfflineNote(interceptEnabled);
      return;
    }
  } catch {
    // Offline fallback below.
  } finally {
    clearTimeout(timeoutId);
  }
  isRillportOnline = false;
  badge.textContent = "Rillport Offline";
  badge.className = "badge offline";
  updateOfflineNote(interceptEnabled);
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
    updateOfflineNote(toggle.checked);
  });

  void checkRillportHealth(settings.ipcPort, settings.interceptDownloads);
});
