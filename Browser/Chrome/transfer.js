export const host = "local.nibble.bridge";

export function direct(value) {
  if (typeof value !== "string" || !value || /\s/.test(value) || value.length > 16384) return false;
  try {
    const url = new URL(value);
    return ["https:", "http:"].includes(url.protocol) && !!url.hostname && !url.username && !url.password;
  } catch { return false; }
}

// Unknown lengths, redirects, unclassified dangers and private sessions remain in Chrome.
export function eligible(item, threshold) {
  return Number.isInteger(threshold) && threshold >= 1 && threshold <= 1048576 &&
    item?.state === "in_progress" && !item.paused && !item.incognito && !item.byExtensionId &&
    item.danger === "safe" && Number.isSafeInteger(item.totalBytes) &&
    item.totalBytes >= threshold * 1048576 && item.bytesReceived < item.totalBytes &&
    direct(item.url) && (!item.finalUrl || item.url === item.finalUrl) &&
    !/^(text\/html|application\/xhtml\+xml)\b/i.test(item.mime || "");
}

// Keep Chrome in charge until a public response has been checked. Pause only
// for the short queue commit. Never cancel on timeout, duplicate, or rejection.
export async function handoff(item, threshold, downloads, send, stillEnabled) {
  if (!eligible(item, threshold)) return false;
  const message = { url: item.url, size: item.totalBytes };
  const ready = await send({ type: "prepare", ...message });
  if (!ready?.ok || !await stillEnabled()) return false;
  const [current] = await downloads.search({ id: item.id });
  if (!eligible(current, threshold) || current.url !== item.url || current.totalBytes !== item.totalBytes) return false;
  await downloads.pause(item.id);
  let accepted = false;
  try {
    const result = await send({ type: "take", ...message });
    if (result?.ok && result.added === true) {
      await downloads.cancel(item.id);
      accepted = true;
    }
    return accepted;
  } finally {
    if (!accepted) await downloads.resume(item.id);
  }
}
