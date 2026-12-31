import { direct, eligible, handoff, host } from "./transfer.js";

const send = request => chrome.runtime.sendNativeMessage(host, request);
const pending = new Set();

chrome.runtime.onInstalled.addListener(() => {
  chrome.contextMenus.removeAll(() => chrome.contextMenus.create({
    id: "send", title: "用 Nibble 下载", contexts: ["link"],
    targetUrlPatterns: ["https://*/*", "http://*/*"]
  }));
});

async function feedback(message = "") {
  await chrome.storage.session.set({ message });
  await chrome.action.setBadgeText({ text: message ? "!" : "" });
  await chrome.action.setTitle({ title: message || "Nibble" });
}

chrome.contextMenus.onClicked.addListener(async (info, tab) => {
  if (info.menuItemId !== "send" || !direct(info.linkUrl)) return;
  if (tab?.incognito) return feedback("隐身窗口的链接不会发给 Nibble");
  try {
    const result = await send({ type: "add", url: info.linkUrl });
    await feedback(result?.ok ? "" : "链接未加入队列，请检查本机连接。");
  } catch {
    await feedback("未能连接 Nibble，请先安装本机连接。");
  }
});

async function consider(id, initial) {
  if (pending.has(id)) return;
  pending.add(id);
  try {
    const { threshold } = await chrome.storage.local.get("threshold");
    if (!threshold || !chrome.downloads) return;
    const downloads = chrome.downloads;
    const item = initial ?? (await downloads.search({ id }))[0];
    if (!eligible(item, threshold)) return;
    await handoff(item, threshold, downloads, send, async () =>
      (await chrome.storage.local.get("threshold")).threshold === threshold);
  } catch {
    await feedback("未能完成自动接管，请在浏览器下载列表检查进度。");
  } finally {
    pending.delete(id);
  }
}

// If Chrome learns the size just after onCreated, let onChanged handle it
// without colliding with an outstanding lookup for the unknown-length event.
const created = item => item.totalBytes > 0 ? consider(item.id, item) : undefined;
const changed = delta => {
  if (delta.totalBytes?.current > 0) consider(delta.id);
};
function listen() {
  const downloads = chrome.downloads;
  if (!downloads || downloads.onCreated.hasListener(created)) return;
  downloads.onCreated.addListener(created);
  downloads.onChanged.addListener(changed);
}

listen();
chrome.permissions.onAdded.addListener(permission => {
  if (permission.permissions?.includes("downloads")) listen();
});
chrome.permissions.onRemoved.addListener(permission => {
  if (permission.permissions?.includes("downloads")) chrome.storage.local.remove("threshold");
});
