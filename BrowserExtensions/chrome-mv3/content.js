(() => {
  if (window.__rillportVideoOverlayInstalled) return;
  window.__rillportVideoOverlayInstalled = true;

  const MIN_VIDEO_WIDTH = 160;
  const MIN_VIDEO_HEIGHT = 100;

  let host = null;
  let shadow = null;
  let pill = null;
  let pillLabel = null;
  let flashTimer = null;
  let menu = null;
  let activeVideo = null;
  let hideTimer = null;
  let rafPending = false;
  let lastPointer = { x: -1, y: -1 };

  function formatBytes(bytes) {
    if (!bytes || bytes <= 0) return null;
    if (bytes >= 1024 * 1024 * 1024) return `${(bytes / (1024 * 1024 * 1024)).toFixed(2)} GB`;
    if (bytes >= 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
    return `${Math.round(bytes / 1024)} KB`;
  }

  function ensureOverlay() {
    if (host) return;
    host = document.createElement("div");
    host.id = "rillport-video-overlay-host";
    host.style.cssText = "position:fixed;inset:0;pointer-events:none;z-index:2147483647;";
    shadow = host.attachShadow({ mode: "closed" });

    const style = document.createElement("style");
    style.textContent = `
      .wrap {
        position: fixed;
        display: none;
        flex-direction: column;
        align-items: flex-end;
        gap: 6px;
        pointer-events: auto;
        font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
      }
      .pill {
        display: inline-flex;
        align-items: center;
        gap: 6px;
        padding: 6px 11px;
        border-radius: 999px;
        border: 1px solid rgba(255,255,255,0.22);
        background: rgba(20, 20, 22, 0.88);
        backdrop-filter: blur(12px);
        -webkit-backdrop-filter: blur(12px);
        color: #fff;
        font-size: 12px;
        font-weight: 600;
        cursor: pointer;
        box-shadow: 0 4px 14px rgba(0,0,0,0.35);
        transition: transform 0.12s ease, background 0.12s ease;
      }
      .pill:hover {
        background: #0a84ff;
        transform: translateY(-1px);
      }
      .pill svg {
        width: 15px;
        height: 15px;
        flex-shrink: 0;
        display: block;
      }
      .menu {
        display: none;
        flex-direction: column;
        gap: 4px;
        width: 240px;
        padding: 6px;
        border-radius: 10px;
        border: 1px solid rgba(255,255,255,0.16);
        background: rgba(24, 24, 26, 0.95);
        backdrop-filter: blur(14px);
        -webkit-backdrop-filter: blur(14px);
        box-shadow: 0 10px 28px rgba(0,0,0,0.45);
      }
      .menu-item {
        display: flex;
        align-items: center;
        justify-content: space-between;
        gap: 8px;
        padding: 6px 8px;
        border-radius: 6px;
        border: none;
        background: transparent;
        color: #f5f5f7;
        font-size: 12px;
        text-align: left;
        cursor: pointer;
      }
      .menu-item:hover {
        background: rgba(10, 132, 255, 0.28);
      }
      .menu-name {
        overflow: hidden;
        text-overflow: ellipsis;
        white-space: nowrap;
        flex: 1;
      }
      .menu-meta {
        color: #a1a1a6;
        font-size: 11px;
        font-variant-numeric: tabular-nums;
        flex-shrink: 0;
      }
    `;

    const wrap = document.createElement("div");
    wrap.className = "wrap";

    pill = document.createElement("button");
    pill.type = "button";
    pill.className = "pill";

    const svgNS = "http://www.w3.org/2000/svg";
    const icon = document.createElementNS(svgNS, "svg");
    icon.setAttribute("viewBox", "220 200 584 584");
    icon.setAttribute("fill", "currentColor");
    icon.setAttribute("aria-hidden", "true");

    const upper = document.createElementNS(svgNS, "path");
    upper.setAttribute(
      "d",
      "M 276 764 L 276 384 A 164 164 0 0 1 440 220 L 584 220 A 164 164 0 0 1 748 384 L 748 408 L 644 408 L 644 384 A 60 60 0 0 0 584 324 L 440 324 A 60 60 0 0 0 380 384 L 380 660 Z"
    );
    const lower = document.createElementNS(svgNS, "path");
    lower.setAttribute("opacity", "0.88");
    lower.setAttribute(
      "d",
      "M 728 456 L 728 548 L 672 548 A 56 56 0 0 0 616 604 L 616 640 L 680 640 L 572.5 747.5 A 12 12 0 0 1 555.5 747.5 L 448 640 L 512 640 L 512 604 A 160 160 0 0 1 672 444 L 716 444 A 12 12 0 0 1 728 456 Z"
    );
    icon.appendChild(upper);
    icon.appendChild(lower);

    pillLabel = document.createElement("span");
    pillLabel.textContent = "Download with Rillport";
    pill.appendChild(icon);
    pill.appendChild(pillLabel);

    menu = document.createElement("div");
    menu.className = "menu";

    wrap.appendChild(pill);
    wrap.appendChild(menu);
    shadow.appendChild(style);
    shadow.appendChild(wrap);

    wrap.addEventListener("mouseenter", () => clearTimeout(hideTimer));
    wrap.addEventListener("mouseleave", () => scheduleHide());

    pill.addEventListener("click", async (e) => {
      e.preventDefault();
      e.stopPropagation();
      if (!activeVideo) return;

      const directSrc = activeVideo.currentSrc || activeVideo.src || "";
      if (/^https?:/i.test(directSrc)) {
        await triggerDownload(directSrc, null, "direct");
        return;
      }

      // Video uses blob: (MSE such as YouTube, Threads, Instagram).
      // Resolve the closest post/video permalink so yt-dlp can extract & mux full MP4.
      const pageTarget = resolveVideoPageURL(activeVideo);
      await triggerDownload(pageTarget, null, "page");
    });

    (document.body || document.documentElement).appendChild(host);
  }

  function flashPill(text) {
    if (!pillLabel) return;
    if (flashTimer) clearTimeout(flashTimer);
    pillLabel.textContent = text;
    flashTimer = setTimeout(() => {
      if (pillLabel) pillLabel.textContent = "Download with Rillport";
      flashTimer = null;
    }, 1500);
  }

  function isSupportedPostHref(rawHref) {
    if (!rawHref) return false;
    try {
      const parsed = new URL(rawHref, window.location.origin);
      if (/instagram\.com$/i.test(parsed.hostname)) {
        if (/^\/reels\/audio\//i.test(parsed.pathname)) return false;
      }
      return true;
    } catch {
      return false;
    }
  }

  function findPostLink(container, selector) {
    if (!container?.querySelectorAll) return null;
    const links = container.querySelectorAll(selector);
    for (const link of links) {
      if (link?.href && isSupportedPostHref(link.href)) {
        return link;
      }
    }
    return null;
  }

  function normalizeSocialPostURL(rawUrl) {
    try {
      const parsed = new URL(rawUrl);
      if (/threads\.(com|net)$/i.test(parsed.hostname) && parsed.pathname.endsWith("/media")) {
        parsed.pathname = parsed.pathname.slice(0, -"/media".length);
        return parsed.toString();
      }
      if (/instagram\.com$/i.test(parsed.hostname)) {
        const igMatch = parsed.pathname.match(/^\/(p|reel|reels|tv)\/([^/]+)/i);
        if (igMatch && igMatch[2].toLowerCase() !== "audio") {
          parsed.pathname = `/${igMatch[1]}/${igMatch[2]}/`;
          parsed.search = "";
          return parsed.toString();
        }
      }
    } catch {
      // Keep original URL if unparseable.
    }
    return rawUrl;
  }

  function resolveVideoPageURL(video) {
    // On YouTube watch pages, the main player sits inside #movie_player/#player;
    // never climb out into #columns where sidebar "Up Next" /watch links live.
    if (video.closest?.("#movie_player, ytd-watch-flexy #player")) {
      return window.location.href;
    }

    const postSelector = 'a[href*="/post/"], a[href*="/p/"], a[href*="/reel/"], a[href*="/reels/"], a[href*="/tv/"], a[href*="/stories/"], a[href*="/status/"], a[href*="/watch"], a[href*="/shorts/"], a[href*="/video/"], a[href*="/photo/"]';

    // Search only within an enclosing feed card/post container when present.
    const card = video.closest?.(
      'ytd-rich-item-renderer, ytd-video-renderer, ytd-compact-video-renderer, ytd-reel-video-renderer, [data-e2e="recommend-list-item-container"], [data-e2e="user-post-item"], [data-pressable-container="true"], article, [data-testid="tweet"]'
    );
    if (card) {
      const link = findPostLink(card, postSelector);
      if (link?.href) {
        return normalizeSocialPostURL(link.href);
      }
    }

    if (/tiktok\.com$/i.test(window.location.hostname)) {
      const wrapper = video.closest?.('[id^="xgwrapper-"]');
      const idMatch = wrapper?.id?.match(/(\d{15,22})$/);
      if (idMatch) {
        const container = card || wrapper.closest?.('div[class*="DivItemContainer"], div[data-e2e]') || document;
        const authorLink = container.querySelector?.('a[href*="/@"]');
        const handleMatch = authorLink?.getAttribute("href")?.match(/\/@([^/?#]+)/);
        const handle = handleMatch ? handleMatch[1] : "_";
        return `https://www.tiktok.com/@${handle}/video/${idMatch[1]}`;
      }
    }

    if (
      /\/(watch|shorts|post|p|reel|reels|tv|stories|status|video|photo)\b/i.test(window.location.pathname)
      && isSupportedPostHref(window.location.href)
    ) {
      return normalizeSocialPostURL(window.location.href);
    }

    let node = video.parentElement;
    for (let depth = 0; depth < 18 && node; depth += 1) {
      if (node.tagName === "MAIN" || node.tagName === "BODY" || node.id === "columns") break;
      const link = findPostLink(node, postSelector);
      if (link?.href) {
        return normalizeSocialPostURL(link.href);
      }
      node = node.parentElement;
    }
    return normalizeSocialPostURL(window.location.href);
  }

  async function triggerDownload(url, filename, kind = "direct") {
    menu.style.display = "none";
    try {
      await chrome.runtime.sendMessage({
        type: "SEND_TO_RILLPORT",
        payload: {
          url,
          filename,
          pageUrl: window.location.href,
          kind
        }
      });
      flashPill("Sent to Rillport ✓");
    } catch {
      flashPill("Reload tab ↻");
    }
  }

  function renderMenu(items) {
    menu.innerHTML = "";
    for (const item of items) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "menu-item";

      const name = document.createElement("span");
      name.className = "menu-name";
      name.textContent = item.filename;

      const meta = document.createElement("span");
      meta.className = "menu-meta";
      const size = formatBytes(item.sizeBytes);
      meta.textContent = size ? `${item.kind} • ${size}` : item.kind;

      btn.appendChild(name);
      btn.appendChild(meta);
      btn.addEventListener("click", (e) => {
        e.preventDefault();
        e.stopPropagation();
        void triggerDownload(item.url, item.filename);
      });
      menu.appendChild(btn);
    }
    menu.style.display = "flex";
  }

  function positionOverVideo(video) {
    ensureOverlay();
    const wrap = pill.parentElement;
    const rect = video.getBoundingClientRect();
    if (
      rect.width < MIN_VIDEO_WIDTH ||
      rect.height < MIN_VIDEO_HEIGHT ||
      rect.bottom < 0 ||
      rect.top > window.innerHeight
    ) {
      wrap.style.display = "none";
      return;
    }

    activeVideo = video;
    const top = Math.max(8, rect.top + 10);
    const right = Math.max(8, window.innerWidth - rect.right + 10);
    wrap.style.top = `${top}px`;
    wrap.style.right = `${right}px`;
    wrap.style.display = "flex";
  }

  function scheduleHide() {
    clearTimeout(hideTimer);
    hideTimer = setTimeout(() => {
      if (pill?.parentElement) {
        pill.parentElement.style.display = "none";
        if (menu) menu.style.display = "none";
      }
    }, 350);
  }

  function findVideoAtPoint(x, y) {
    const videos = document.querySelectorAll("video");
    for (const video of videos) {
      const rect = video.getBoundingClientRect();
      if (rect.width < MIN_VIDEO_WIDTH || rect.height < MIN_VIDEO_HEIGHT) continue;
      if (x >= rect.left && x <= rect.right && y >= rect.top && y <= rect.bottom) {
        return video;
      }
    }
    return null;
  }

  document.addEventListener(
    "pointermove",
    (e) => {
      lastPointer = { x: e.clientX, y: e.clientY };
      if (rafPending) return;
      rafPending = true;
      requestAnimationFrame(() => {
        rafPending = false;
        const hovered = findVideoAtPoint(lastPointer.x, lastPointer.y);
        if (hovered) {
          clearTimeout(hideTimer);
          positionOverVideo(hovered);
        } else if (pill?.parentElement?.style.display === "flex" && menu?.style.display !== "flex") {
          scheduleHide();
        }
      });
    },
    { passive: true, capture: true }
  );

  document.addEventListener(
    "play",
    (e) => {
      if (e.target instanceof HTMLVideoElement) {
        clearTimeout(hideTimer);
        positionOverVideo(e.target);
      }
    },
    true
  );

  window.addEventListener(
    "scroll",
    () => {
      if (activeVideo && pill?.parentElement?.style.display === "flex") {
        positionOverVideo(activeVideo);
      }
    },
    { passive: true, capture: true }
  );
})();
