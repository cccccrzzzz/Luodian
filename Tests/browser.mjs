import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";

const read = name => readFileSync("Browser/Chrome/" + name, "utf8");
const moduleURL = code => "data:text/javascript;base64," + Buffer.from(code).toString("base64");
const manifest = JSON.parse(read("manifest.json"));
const id = createHash("sha256").update(Buffer.from(manifest.key, "base64")).digest("hex")
  .slice(0, 32).replace(/[0-9a-f]/g, c => "abcdefghijklmnop"[parseInt(c, 16)]);
for (const path of ["Browser/Host/main.swift", "Scripts/browser.sh"]) {
  assert(readFileSync(path, "utf8").includes("chrome-extension://" + id + "/"));
}
assert.deepEqual(manifest.optional_permissions, ["downloads"]);
assert.deepEqual(manifest.permissions, ["contextMenus", "nativeMessaging", "storage"]);
assert(!manifest.host_permissions && !manifest.content_scripts);
for (const name of Object.values(manifest.icons)) assert(read(name).length > 0);
const source = moduleURL(read("transfer.js"));
const { handoff, eligible, direct } = await import(source);
for (const link of ["file:///private", "blob:https://example.org/x", "javascript:alert(1)", "data:,test",
                    "https://a:b@example.org", "https://example.org/a\nhttps://example.org/b"]) {
  assert(!direct(link));
}

const item = { id: 7, state: "in_progress", url: "https://example.org/file.zip",
  totalBytes: 100 * 1048576, bytesReceived: 10000, danger: "safe", mime: "application/zip" };
assert(eligible(item, 100));
assert(!eligible(item, 101));
assert(!eligible(item, 0));
for (const flag of [{ paused: true }, { state: "complete" }, { state: "interrupted" }, { danger: "uncommon" },
  { totalBytes: -1 }, { url: "blob:" + item.url }, { byExtensionId: "test" }, { incognito: true },
  { finalUrl: "https://other.org/bounce" }, { mime: "text/html" }]) assert(!eligible({ ...item, ...flag }, 10));

const calls = [];
let current = item;
const downloads = {
  search: async () => [current],
  pause: async id => { assert.equal(id, 7); calls.push("pause"); },
  resume: async () => calls.push("resume"),
  cancel: async () => calls.push("cancel")
};
const enabled = async () => true;
const success = async m => { calls.push(m.type); return { ok: true, added: true }; };
assert(await handoff(item, 100, downloads, success, enabled));
assert.deepEqual(calls.splice(0), ["prepare", "pause", "take", "cancel"]);
assert(!await handoff(item, 100, downloads, async () => ({ ok: false }), enabled));
assert.deepEqual(calls, []);
for (const result of [{ ok: true, added: false }, { ok: false }, undefined]) {
  assert(!await handoff(item, 100, downloads, async m => m.type === "prepare" ? { ok: true } : result, enabled));
  assert.deepEqual(calls.splice(0), ["pause", "resume"]);
}
await assert.rejects(handoff(item, 100, downloads, async m => {
  if (m.type === "prepare") return { ok: true };
  throw Error("disconnected");
}, enabled));
assert.deepEqual(calls.splice(0), ["pause", "resume"]);
assert(!await handoff(item, 100, downloads, success, async () => false));
assert.deepEqual(calls.splice(0), ["prepare"]);
current = { ...item, paused: true };
assert(!await handoff(item, 100, downloads, success, enabled));
assert.deepEqual(calls.splice(0), ["prepare"]);
current = item;

const event = () => ({
  addListener(f) { this.fire = f; },
  hasListener(f) { return this.fire === f; }
});
const messages = [];
let menu, threshold;
const store = { get: async () => ({ threshold }), set: async () => {}, remove: async () => { threshold = undefined; } };
globalThis.chrome = {
  contextMenus: { onClicked: event(), create: m => { menu = m; }, removeAll: then => then() },
  runtime: { onInstalled: event(), sendNativeMessage: async (host, msg) => {
    assert.equal(host, "local.nibble.bridge");
    messages.push(msg);
    return { ok: true, added: true };
  } },
  storage: { local: store, session: store },
  action: { setBadgeText: async () => {}, setTitle: async () => {} },
  permissions: { onAdded: event(), onRemoved: event() }
};
await import(moduleURL(read("worker.js").replace("./transfer.js", source)));
chrome.runtime.onInstalled.fire();
assert.deepEqual(menu.contexts, ["link"]);
await chrome.contextMenus.onClicked.fire({ menuItemId: menu.id, linkUrl: item.url });
await chrome.contextMenus.onClicked.fire({ menuItemId: menu.id, linkUrl: item.url }, { incognito: true });
assert.deepEqual(messages.splice(0), [{ type: "add", url: item.url }]);
chrome.downloads = { ...downloads, onCreated: event(), onChanged: event() };
chrome.permissions.onAdded.fire({ permissions: ["downloads"] });
await chrome.downloads.onCreated.fire(item);
assert.deepEqual(messages, []);
threshold = 100;
await chrome.downloads.onCreated.fire(item);
assert.deepEqual(messages.splice(0).map(m => m.type), ["prepare", "take"]);
assert.deepEqual(calls.splice(0), ["pause", "cancel"]);
chrome.permissions.onRemoved.fire({ permissions: ["downloads"] });
assert.equal(threshold, undefined);
console.log("Extension OK: origin, permissions, context menu, selection, race, fallback and opt-out");
