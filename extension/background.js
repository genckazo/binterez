const ENDPOINT = "http://127.0.0.1:47821/slap";

async function slap(url, page) {
  try {
    const response = await fetch(ENDPOINT, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ url, page }),
    });
    return await response.json();
  } catch (error) {
    return { ok: false, error: "offline" };
  }
}

chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  if (message?.type !== "slap") return;
  slap(message.url, message.page).then(sendResponse);
  return true; // keep the channel open for the async reply
});

// Right-click any image on any site → Slap to Binterez.
chrome.runtime.onInstalled.addListener(() => {
  chrome.contextMenus.removeAll(() => {
    chrome.contextMenus.create({ id: "binterez-slap", title: "Slap to Binterez", contexts: ["image"] });
  });
});

chrome.contextMenus.onClicked.addListener(async (info) => {
  if (info.menuItemId !== "binterez-slap" || !info.srcUrl) return;
  const result = await slap(info.srcUrl, info.pageUrl);
  chrome.action.setBadgeBackgroundColor({ color: result.ok ? "#1a7f37" : "#b3261e" });
  chrome.action.setBadgeText({ text: result.ok ? "✓" : "!" });
  setTimeout(() => chrome.action.setBadgeText({ text: "" }), 1800);
});
