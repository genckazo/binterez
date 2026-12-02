(() => {
  if (window.__binterez) return;
  window.__binterez = true;

  const MIN_SIZE = 120; // smaller images are avatars and icons, not pins
  const BULK_CAP = 500;
  const BULK_STEP_MS = 500;
  const BULK_IDLE_STEPS = 5; // stop after this many scroll steps without a new pin
  const BOARDS_TTL_MS = 5000;

  // ───────────────────────────── elements ─────────────────────────────

  function el(tag, props, ...children) {
    const node = Object.assign(document.createElement(tag), props || {});
    node.append(...children);
    return node;
  }

  const mainButton = el("button", { type: "button", className: "binterez-main", textContent: "Slap", title: "Send to Binterez (S)" });
  const caretButton = el("button", { type: "button", className: "binterez-caret", textContent: "▾", title: "Choose a board (1–9)" });
  caretButton.setAttribute("aria-label", "Choose a board");
  const button = el("div", { id: "binterez-slap" }, mainButton, caretButton);
  const menu = el("div", { id: "binterez-menu" });
  const toast = el("div", { id: "binterez-toast" });
  const bulk = el("div", { id: "binterez-bulk" });

  let target = null; // the <img> (or poster-only <video>) under the cursor
  let mouse = { x: -1, y: -1 };
  let queued = false;
  let toastTimer = 0;
  let menuOpen = false;
  let boardsCache = null; // { at, result }
  let job = null; // the running "Slap all", if any
  let bulkDismissed = false;
  let bulkShownFor = null;

  try {
    bulkDismissed = sessionStorage.getItem("binterez-bulk-dismissed") === "1";
  } catch (error) {
    // storage blocked: the pill just comes back on the next page load
  }

  function mount() {
    if (!button.isConnected) document.documentElement.append(button, menu, toast);
  }

  // ───────────────────────────── messaging ─────────────────────────────

  function send(message) {
    return new Promise((resolve) => {
      try {
        chrome.runtime.sendMessage(message, (result) => {
          if (chrome.runtime.lastError || !result) resolve({ ok: false, error: "reload" });
          else resolve(result);
        });
      } catch (error) {
        resolve({ ok: false, error: "reload" }); // extension was reloaded under this tab
      }
    });
  }

  function explain(result) {
    if (result?.error === "offline") return "Open the Binterez app first";
    if (result?.error === "reload") return "Reload this tab to reconnect Binterez";
    if (result?.error === "timeout") return "Binterez took too long to answer";
    return result?.error || "Couldn't slap that one";
  }

  async function getBoards(force) {
    if (!force && boardsCache && Date.now() - boardsCache.at < BOARDS_TTL_MS) return boardsCache.result;
    const result = await send({ type: "boards" });
    boardsCache = result.ok ? { at: Date.now(), result } : null;
    return result;
  }

  function say(text, ok) {
    mount();
    toast.textContent = text;
    toast.className = ok ? "binterez-show binterez-ok" : "binterez-show binterez-bad";
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => (toast.className = ""), 2200);
  }

  // ───────────────────────────── reading a pin ─────────────────────────────

  function srcOf(node) {
    return node.currentSrc || node.src || "";
  }

  function hostOf(url) {
    try {
      return new URL(url, location.href).hostname;
    } catch (error) {
      return "";
    }
  }

  function bigEnough(node) {
    const rect = node.getBoundingClientRect();
    return rect.width >= MIN_SIZE && rect.height >= MIN_SIZE;
  }

  function isPinImage(node) {
    return node.tagName === "IMG" && srcOf(node).includes("pinimg.com") && bigEnough(node);
  }

  function isPinVideo(node) {
    return node.tagName === "VIDEO" && (node.poster || "").includes("pinimg.com") && bigEnough(node);
  }

  function findTarget(x, y) {
    const stack = document.elementsFromPoint(x, y);
    for (const node of stack) if (isPinImage(node)) return node;
    for (const node of stack) if (isPinVideo(node)) return node; // video pin with no <img> at all
    return null;
  }

  // Largest image the page knows about; the app upgrades it to the original file.
  // A .gif candidate wins outright so animated pins stay animated.
  function bestUrl(img) {
    let best = srcOf(img);
    let bestWidth = 0;
    let gif = /\.gif(\?|$)/i.test(best) ? best : "";
    for (const part of (img.getAttribute("srcset") || "").split(",")) {
      const [url, size] = part.trim().split(/\s+/);
      if (!url) continue;
      if (/\.gif(\?|$)/i.test(url)) gif = url;
      const width = parseFloat(size) || 0;
      if (width > bestWidth) {
        best = url;
        bestWidth = width;
      }
    }
    return new URL(gif || best, location.href).href;
  }

  // The <video> belonging to the same pin as this image: climb until the ancestor
  // starts to contain other pins.
  function nearbyVideo(img) {
    let node = img.parentElement;
    for (let depth = 0; node && depth < 8 && node !== document.body; depth++, node = node.parentElement) {
      let pins = 0;
      for (const other of node.getElementsByTagName("img")) if (isPinImage(other)) pins++;
      if (pins > 1) return null;
      const video = node.querySelector("video");
      if (video) return video;
    }
    return null;
  }

  const SHARDS = "((?:[0-9a-f]{2}/){3}[0-9a-f]+)";
  const DIRECT_MP4 = /^https?:\/\/v\d*\.pinimg\.com\/videos\/[^?#]+\.mp4/i;
  const HLS = new RegExp(`^https?://(v\\d*\\.pinimg\\.com)/videos/(\\w+)/hls/${SHARDS}[^/]*\\.m3u8`, "i");
  const THUMBNAIL = new RegExp(`/videos/thumbnails/originals/${SHARDS}\\.\\d+\\.(?:jpe?g|png|webp)`, "i");

  // Best guess at a plain MP4 for a Pinterest video (they stream as HLS). The app
  // falls back to the image when the guess doesn't download as a playable video.
  function videoUrl(video, img) {
    const candidates = [video.currentSrc, video.getAttribute("src")];
    for (const source of video.querySelectorAll("source")) candidates.push(source.getAttribute("src"));
    candidates.push(video.poster, img ? srcOf(img) : "");
    const urls = candidates.filter((value) => typeof value === "string" && value && !value.startsWith("blob:"));
    for (const url of urls) {
      const match = DIRECT_MP4.exec(url);
      if (match) return match[0];
    }
    for (const url of urls) {
      const match = HLS.exec(url);
      if (match) return `https://${match[1]}/videos/${match[2]}/720p/${match[3]}.mp4`;
    }
    for (const url of urls) {
      const match = THUMBNAIL.exec(url);
      if (match) return `https://v1.pinimg.com/videos/mc/720p/${match[1]}.mp4`;
    }
    return "";
  }

  function pageUrl(node) {
    const link = node.closest('a[href*="/pin/"]');
    return link ? new URL(link.getAttribute("href"), location.href).href : "";
  }

  // What to send for a hovered node, or null if there is no image.
  function describe(node) {
    const img = node.tagName === "IMG" ? node : null;
    const video = img ? nearbyVideo(img) : node;
    let url = img ? bestUrl(img) : "";
    let mp4 = "";
    if (video) {
      mp4 = videoUrl(video, img);
      const poster = video.poster || "";
      if (poster.includes("pinimg.com") && (mp4 || !url)) url = new URL(poster, location.href).href;
    }
    if (!url) return null;
    const pin = pageUrl(node);
    const title = (img?.alt || node.getAttribute("aria-label") || "").trim();
    const item = { url, page: pin || location.href, title, linked: Boolean(pin) };
    if (mp4) item.video = mp4;
    return item;
  }

  // ───────────────────────────── hover button ─────────────────────────────

  function refresh() {
    queued = false;
    if (menuOpen) return; // keep the pin the menu was opened for
    target = mouse.x < 0 ? null : findTarget(mouse.x, mouse.y);
    if (!target) {
      button.classList.remove("binterez-show");
      return;
    }
    mount();
    const rect = target.getBoundingClientRect();
    button.style.left = `${Math.max(8, rect.left + 10)}px`;
    button.style.top = `${Math.min(window.innerHeight - 44, Math.max(8, rect.top + rect.height / 2 - 17))}px`;
    button.classList.add("binterez-show");
  }

  function schedule() {
    if (queued) return;
    queued = true;
    setTimeout(refresh, 30);
  }

  async function slap(node, boardId) {
    const item = node && describe(node);
    if (!item) return;
    button.classList.add("binterez-busy");
    const message = { type: "slap", url: item.url, page: item.page, title: item.title };
    if (item.video) message.video = item.video;
    if (boardId) message.board = boardId;
    const result = await send(message);
    button.classList.remove("binterez-busy");
    if (result.ok) say(`Slapped onto ${result.board || "Binterez"}`, true);
    else say(explain(result), false);
  }

  async function slapToNth(node, index) {
    const info = await getBoards(false);
    if (!info.ok) return say(explain(info), false);
    const board = info.boards[index];
    if (!board) return say(info.boards.length ? `There is no board ${index + 1}` : "Update the Binterez app to pick boards", false);
    slap(node, board.id);
  }

  // ───────────────────────────── board picker ─────────────────────────────

  function placeMenu() {
    const anchor = button.getBoundingClientRect();
    const height = menu.offsetHeight;
    const below = anchor.bottom + 6;
    const top = below + height > window.innerHeight - 8 ? Math.max(8, anchor.top - 6 - height) : below;
    menu.style.left = `${Math.max(8, Math.min(anchor.left, window.innerWidth - menu.offsetWidth - 8))}px`;
    menu.style.top = `${top}px`;
  }

  function fillMenu(info) {
    menu.replaceChildren();
    if (!info) {
      menu.append(el("div", { className: "binterez-note", textContent: "Loading boards…" }));
    } else if (!info.ok) {
      menu.append(el("div", { className: "binterez-note", textContent: explain(info) }));
    } else if (!info.boards.length) {
      menu.append(el("div", { className: "binterez-note", textContent: "Update the Binterez app to pick boards" }));
    } else {
      info.boards.forEach((board, index) => {
        const row = el(
          "button",
          { type: "button", className: "binterez-board" },
          el("span", { className: "binterez-key", textContent: index < 9 ? String(index + 1) : "" }),
          el("span", { className: "binterez-name", textContent: board.name || "Untitled" })
        );
        if (board.id === info.current) row.classList.add("binterez-current");
        row.addEventListener("click", (event) => {
          event.preventDefault();
          event.stopPropagation();
          const node = target;
          closeMenu();
          slap(node, board.id);
        });
        menu.append(row);
      });
    }
    placeMenu();
  }

  async function openMenu() {
    if (!target) return;
    menuOpen = true;
    mount();
    menu.classList.add("binterez-show");
    fillMenu(null);
    const info = await getBoards(true);
    if (menuOpen) fillMenu(info);
  }

  function closeMenu() {
    if (!menuOpen) return;
    menuOpen = false;
    menu.classList.remove("binterez-show");
    schedule();
  }

  // ───────────────────────────── slap all ─────────────────────────────

  const RESERVED = new Set([
    "pin", "search", "ideas", "settings", "business", "today", "about", "login", "signup", "oauth", "password",
    "discover", "topics", "homefeed", "news_hub", "notifications", "messages", "resource", "videos", "shopping",
    "explore", "categories", "following", "_",
  ]);

  // Board pages (/<user>/<board>/, optionally /<section>/), search results and idea pages.
  function isBulkPage() {
    const parts = location.pathname.split("/").filter(Boolean);
    if (parts[0] === "search" || parts[0] === "ideas") return true;
    if (parts.length < 2 || parts.length > 3) return false;
    return !RESERVED.has(parts[0]) && !parts[1].startsWith("_");
  }

  function sleep(ms) {
    return new Promise((resolve) => setTimeout(resolve, ms));
  }

  function bulkButton(label, className, onClick) {
    const node = el("button", { type: "button", className, textContent: label });
    node.addEventListener("click", (event) => {
      event.preventDefault();
      event.stopPropagation();
      onClick();
    });
    return node;
  }

  function showBulk(text, ...buttons) {
    bulk.replaceChildren(...(text ? [el("span", { className: "binterez-label", textContent: text })] : []), ...buttons);
    if (!bulk.isConnected) document.documentElement.append(bulk);
    bulk.classList.add("binterez-show");
  }

  function hideBulk() {
    bulk.classList.remove("binterez-show");
    bulkShownFor = null;
  }

  function showBulkIdle() {
    bulk.classList.remove("binterez-working");
    const dismiss = bulkButton("×", "binterez-dismiss", () => {
      bulkDismissed = true;
      try {
        sessionStorage.setItem("binterez-bulk-dismissed", "1");
      } catch (error) {
        // dismissed for this page view only
      }
      hideBulk();
    });
    dismiss.title = "Hide";
    const start = bulkButton("Slap all", "binterez-start", slapAll);
    start.title = "Send every pin on this page to Binterez";
    showBulk("", start, dismiss);
  }

  // Pinterest is a single-page app: re-check the address now and then.
  function watchPage() {
    if (!job) {
      const wanted = !bulkDismissed && isBulkPage();
      if (wanted && bulkShownFor !== location.href) {
        bulkShownFor = location.href;
        showBulkIdle();
      } else if (!wanted && bulkShownFor) {
        hideBulk();
      }
    }
    setTimeout(watchPage, 1000);
  }

  // Add every pin currently in the DOM to `found` (Pinterest only keeps the ones near
  // the viewport, so this runs after every scroll step).
  function collect(found) {
    const feed = document.querySelector('[data-test-id="board-feed"]');
    const scope = feed && feed.querySelector("img") ? feed : document;
    const nodes = [...scope.querySelectorAll("img")].filter((img) => hostOf(srcOf(img)) === "i.pinimg.com" && bigEnough(img));
    for (const video of scope.querySelectorAll("video")) {
      if (hostOf(video.poster || "") === "i.pinimg.com" && bigEnough(video) && !video.parentElement?.querySelector("img")) nodes.push(video);
    }
    for (const node of nodes) {
      const item = describe(node);
      if (!item) continue;
      // one entry per pin: its page when known, else the image path without the size folder
      const key = item.linked ? item.page : item.url.replace(/^https?:\/\/[^/]+\/[^/]+\//, "");
      if (!found.has(key)) found.set(key, item);
    }
  }

  async function gather(run) {
    const scroller = document.scrollingElement || document.documentElement;
    const startY = scroller.scrollTop;
    const jump = (top) => window.scrollTo({ top, behavior: "instant" });
    const found = new Map();
    jump(0);
    await sleep(BULK_STEP_MS);
    let idle = 0;
    while (!run.cancelled && found.size < BULK_CAP && idle < BULK_IDLE_STEPS) {
      const before = found.size;
      collect(found);
      idle = found.size > before ? 0 : idle + 1;
      run.status(`Finding pins… ${Math.min(found.size, BULK_CAP)}`);
      jump(scroller.scrollTop + window.innerHeight * 0.8);
      await sleep(BULK_STEP_MS);
    }
    jump(startY);
    let items = [...found.values()];
    // Real pins link to their pin page; when any do, drop the rest (covers, banners).
    if (items.some((item) => item.linked)) items = items.filter((item) => item.linked);
    return items.slice(0, BULK_CAP);
  }

  async function slapAll() {
    if (job) return;
    const run = { cancelled: false, status: null, decide: null };
    job = run;
    const cancel = bulkButton("Cancel", "binterez-cancel", () => {
      run.cancelled = true;
      if (run.decide) run.decide(false);
    });
    run.status = (text) => showBulk(text, cancel);
    bulk.classList.add("binterez-working");

    const finish = (text, ok) => {
      job = null;
      if (text) say(text, ok);
      if (!bulkDismissed && isBulkPage()) {
        bulkShownFor = location.href;
        showBulkIdle();
      } else {
        hideBulk();
      }
    };

    run.status("Checking Binterez…");
    const info = await getBoards(true);
    if (!info.ok) return finish(explain(info), false);
    const boardName = info.board || "Binterez";

    const items = await gather(run);
    if (run.cancelled) return finish("Slap all cancelled", false);
    if (!items.length) return finish("No pins found on this page", false);

    const plural = items.length === 1 ? "pin" : "pins";
    const go = await new Promise((resolve) => {
      run.decide = resolve;
      showBulk(`Slap ${items.length} ${plural} onto ${boardName}?`, bulkButton("Slap", "binterez-go", () => resolve(true)), cancel);
    });
    run.decide = null;
    if (!go) return finish("Slap all cancelled", false);

    let sent = 0;
    let failed = 0;
    let landed = boardName;
    let stopped = "";
    for (let index = 0; index < items.length && !run.cancelled; index++) {
      run.status(`Slapping ${index + 1} / ${items.length}`);
      const { url, page, title, video } = items[index];
      const result = await send({ type: "slap", url, page, title, video });
      if (result.ok) {
        sent++;
        landed = result.board || landed;
      } else if (result.error === "offline" || result.error === "reload") {
        stopped = explain(result); // no point hammering a dead connection
        break;
      } else {
        failed++;
      }
    }

    const tail = failed ? ` (${failed} failed)` : "";
    if (stopped) finish(`${stopped} · ${sent} of ${items.length} slapped`, false);
    else if (run.cancelled) finish(`Stopped: ${sent} of ${items.length} slapped onto ${landed}${tail}`, sent > 0);
    else finish(`Slapped ${sent} ${sent === 1 ? "pin" : "pins"} onto ${landed}${tail}`, sent > 0);
  }

  // ───────────────────────────── events ─────────────────────────────

  document.addEventListener("mousemove", (event) => {
    mouse = { x: event.clientX, y: event.clientY };
    schedule();
  }, { passive: true, capture: true });
  document.addEventListener("scroll", (event) => {
    if (menuOpen && !(event.target instanceof Node && menu.contains(event.target))) closeMenu();
    schedule();
  }, { passive: true, capture: true });
  document.addEventListener("mouseleave", () => {
    mouse = { x: -1, y: -1 };
    schedule();
  });
  document.addEventListener("mousedown", (event) => {
    if (menuOpen && !menu.contains(event.target) && !button.contains(event.target)) closeMenu();
  }, true);

  mainButton.addEventListener("click", (event) => {
    event.preventDefault();
    event.stopPropagation();
    const node = target;
    closeMenu();
    slap(node);
  });
  caretButton.addEventListener("click", (event) => {
    event.preventDefault();
    event.stopPropagation();
    if (menuOpen) closeMenu();
    else openMenu();
  });
  // Keep Pinterest from reacting to presses on our own controls.
  for (const node of [button, menu, bulk]) {
    for (const type of ["mousedown", "mouseup", "pointerdown", "pointerup"]) {
      node.addEventListener(type, (event) => event.stopPropagation());
    }
  }

  function isTyping(event) {
    const nodes = [document.activeElement, event.composedPath ? event.composedPath()[0] : event.target];
    return nodes.some((node) => {
      if (!node || node.nodeType !== 1) return false;
      if (node.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(node.tagName)) return true;
      return /^(textbox|searchbox|combobox)$/.test(node.getAttribute("role") || "");
    });
  }

  document.addEventListener("keydown", (event) => {
    if (typeof event.key !== "string" || event.metaKey || event.ctrlKey || event.altKey || event.repeat || event.isComposing) return;
    if (isTyping(event)) return;
    if (event.key === "Escape") {
      closeMenu();
      return;
    }
    if (!target) return;
    const node = target;
    if (event.key.toLowerCase() === "s") {
      closeMenu();
      slap(node);
    } else if (/^[1-9]$/.test(event.key)) {
      closeMenu();
      slapToNth(node, Number(event.key) - 1);
    } else {
      return;
    }
    event.preventDefault();
    event.stopPropagation();
  }, true);

  watchPage();
})();
