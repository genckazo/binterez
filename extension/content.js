(() => {
  if (window.__binterez) return;
  window.__binterez = true;

  const button = document.createElement("button");
  button.id = "binterez-slap";
  button.type = "button";
  button.textContent = "Slap";
  button.title = "Send to Binterez (S)";

  const toast = document.createElement("div");
  toast.id = "binterez-toast";

  let target = null; // the <img> under the cursor
  let mouse = { x: -1, y: -1 };
  let queued = false;
  let toastTimer = 0;

  function mount() {
    if (!button.isConnected) document.documentElement.append(button, toast);
  }

  function isPinImage(el) {
    if (el.tagName !== "IMG") return false;
    const src = el.currentSrc || el.src || "";
    if (!src.includes("pinimg.com")) return false;
    const rect = el.getBoundingClientRect();
    return rect.width >= 120 && rect.height >= 120;
  }

  function findImage(x, y) {
    for (const el of document.elementsFromPoint(x, y)) {
      if (isPinImage(el)) return el;
    }
    return null;
  }

  function refresh() {
    queued = false;
    target = mouse.x < 0 ? null : findImage(mouse.x, mouse.y);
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

  // Largest image the page knows about; the app upgrades it to the original file.
  function bestUrl(img) {
    let best = img.currentSrc || img.src;
    let bestWidth = 0;
    for (const part of (img.getAttribute("srcset") || "").split(",")) {
      const [url, size] = part.trim().split(/\s+/);
      const width = parseFloat(size) || 0;
      if (url && width > bestWidth) {
        best = url;
        bestWidth = width;
      }
    }
    return new URL(best, location.href).href;
  }

  function pageUrl(img) {
    const link = img.closest('a[href*="/pin/"]');
    return link ? new URL(link.getAttribute("href"), location.href).href : location.href;
  }

  function say(text, ok) {
    mount();
    toast.textContent = text;
    toast.className = ok ? "binterez-show binterez-ok" : "binterez-show binterez-bad";
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => (toast.className = ""), 1800);
  }

  function slap() {
    const img = target;
    if (!img) return;
    button.classList.add("binterez-busy");
    const done = (result) => {
      button.classList.remove("binterez-busy");
      if (result?.ok) say(`Slapped onto ${result.board}`, true);
      else if (result?.error === "offline") say("Open the Binterez app first", false);
      else say(result?.error || "Couldn't slap that one", false);
    };
    try {
      chrome.runtime.sendMessage({ type: "slap", url: bestUrl(img), page: pageUrl(img) }, (result) => {
        if (chrome.runtime.lastError) done({ ok: false, error: "Reload this tab to reconnect Binterez" });
        else done(result);
      });
    } catch (error) {
      done({ ok: false, error: "Reload this tab to reconnect Binterez" });
    }
  }

  document.addEventListener("mousemove", (event) => {
    mouse = { x: event.clientX, y: event.clientY };
    schedule();
  }, { passive: true, capture: true });
  document.addEventListener("scroll", schedule, { passive: true, capture: true });
  document.addEventListener("mouseleave", () => {
    mouse = { x: -1, y: -1 };
    schedule();
  });

  button.addEventListener("click", (event) => {
    event.preventDefault();
    event.stopPropagation();
    slap();
  });
  for (const type of ["mousedown", "mouseup", "pointerdown", "pointerup"]) {
    button.addEventListener(type, (event) => event.stopPropagation());
  }

  document.addEventListener("keydown", (event) => {
    if (event.key.toLowerCase() !== "s" || event.metaKey || event.ctrlKey || event.altKey || event.repeat) return;
    const el = document.activeElement;
    if (el && (el.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName))) return;
    if (!target) return;
    event.preventDefault();
    event.stopPropagation();
    slap();
  }, true);
})();
