// Shared by the Chromium service worker and the Firefox / Safari background page.
// Every call to the Binterez app goes through here; content scripts never touch the API.
const API = "http://127.0.0.1:47821";

// Chromium stops a service worker whose fetch has been pending for 30 s, so stay under it.
const SLAP_TIMEOUT = 25000;
const PING_TIMEOUT = 3000;

async function call(path, options, timeout) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeout);
  try {
    const response = await fetch(API + path, { ...options, signal: controller.signal });
    let data = null;
    try {
      data = await response.json();
    } catch (error) {
      // not JSON: fall through to the status-based error below
    }
    if (data && typeof data === "object") {
      if (typeof data.ok !== "boolean") data.ok = response.ok;
      return data;
    }
    return { ok: false, error: `Binterez answered ${response.status}` };
  } catch (error) {
    return { ok: false, error: controller.signal.aborted ? "timeout" : "offline" };
  } finally {
    clearTimeout(timer);
  }
}

function ping() {
  return call("/ping", { method: "GET" }, PING_TIMEOUT);
}

function slap({ url, page, title, board, video }) {
  const body = { url };
  if (typeof page === "string" && page) body.page = page;
  if (typeof title === "string" && title) body.title = title;
  if (typeof board === "string" && board) body.board = board;
  if (typeof video === "string" && video) body.video = video;
  return call(
    "/slap",
    { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) },
    SLAP_TIMEOUT
  );
}

chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  if (message?.type === "slap" && typeof message.url === "string") {
    slap(message).then(sendResponse);
    return true; // keep the channel open for the async reply
  }
  if (message?.type === "boards") {
    ping().then((result) => {
      if (result.ok && !Array.isArray(result.boards)) result.boards = [];
      sendResponse(result);
    });
    return true;
  }
});

// Right-click any image on any site → Slap to Binterez.
const action = chrome.action || chrome.browserAction;

chrome.runtime.onInstalled.addListener(() => {
  chrome.contextMenus.removeAll(() => {
    chrome.contextMenus.create({ id: "binterez-slap", title: "Slap to Binterez", contexts: ["image"] });
  });
});

chrome.contextMenus.onClicked.addListener(async (info) => {
  if (info.menuItemId !== "binterez-slap" || !info.srcUrl) return;
  const result = await slap({ url: info.srcUrl, page: info.pageUrl });
  if (!action) return;
  action.setBadgeBackgroundColor({ color: result.ok ? "#1a7f37" : "#b3261e" });
  action.setBadgeText({ text: result.ok ? "✓" : "!" });
  setTimeout(() => action.setBadgeText({ text: "" }), 1800);
});
