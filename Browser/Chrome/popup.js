import { host } from "./transfer.js";

const byID = id => document.getElementById(id);
const auto = byID("auto"), size = byID("size"), open = byID("open");
const status = byID("status"), list = byID("jobs"), warning = byID("warning");
const permission = { permissions: ["downloads"] };
const labels = { active: "下载中", paused: "已暂停", failed: "下载失败", queued: "排队中" };

function bytes(value) {
  const unit = Math.min(4, Math.floor(Math.log2(Math.max(1, value)) / 10));
  return Number((value / (1024 ** unit)).toFixed(1)) + " " + ["B", "KiB", "MiB", "GiB", "TiB"][unit];
}

function draw(jobs) {
  const rows = jobs.map(job => {
    const row = document.createElement("li");
    const line = document.createElement("div");
    line.className = "row";
    const name = document.createElement("span");
    name.className = "name";
    name.textContent = name.title = job.name;
    const value = document.createElement("span");
    value.className = "value";
    value.textContent = job.note || (job.phase === "active" && job.total > 0
      ? Math.floor(100 * job.bytes / job.total) + "%" : labels[job.phase]);
    line.append(name, value);
    const progress = document.createElement("progress");
    progress.setAttribute("aria-label", job.name);
    if (job.total > 0) { progress.max = job.total; progress.value = job.bytes; }
    else if (job.phase !== "active") progress.value = 0;
    const detail = document.createElement("small");
    detail.textContent = bytes(job.bytes) + (job.total > 0 ? " / " + bytes(job.total) : "")
      + (job.rate > 0 ? "  ·  " + bytes(job.rate) + "/s" : "");
    row.append(line, progress, detail);
    return row;
  });
  list.replaceChildren(...rows);
}

function alertText(message) {
  warning.textContent = message;
  warning.hidden = !message;
}

function observe() {
  const port = chrome.runtime.connectNative(host);
  let timer;
  const refresh = () => port.postMessage({ type: "status" });
  port.onDisconnect.addListener(() => {
    clearTimeout(timer);
    void chrome.runtime.lastError;
    draw([]);
    status.textContent = "未找到本机连接。请先按项目说明安装。";
    open.disabled = true;
  });
  port.onMessage.addListener(result => {
    if (!result?.ok) { alertText("连接失败，请重启 Nibble。"); return; }
    const jobs = result.jobs || [];
    status.textContent = !result.running ? "Nibble 尚未运行。右键发送链接即可启动。"
      : !jobs.length ? "右键点击网页链接，选择「用 Nibble 下载」。"
      : result.count > jobs.length ? "共 " + result.count + " 项，显示前 " + jobs.length + " 项"
      : result.count + " 项未完成";
    draw(jobs);
    timer = setTimeout(refresh, jobs.some(j => j.phase === "active") ? 1000 : 3500);
  });
  refresh();
}

open.addEventListener("click", async () => {
  try {
    const result = await chrome.runtime.sendNativeMessage(host, { type: "open" });
    if (result?.ok) { window.close(); return; }
  } catch {}
  alertText("请检查 Nibble 路径并重启应用。");
});

auto.addEventListener("change", async () => {
  auto.disabled = true;
  try {
    if (auto.checked) {
      auto.checked = await chrome.permissions.request(permission);
      if (auto.checked) {
        if (!size.validity.valid || !size.value) size.value = 100;
        await chrome.storage.local.set({ threshold: size.valueAsNumber });
      }
    } else {
      await chrome.storage.local.remove("threshold");
      await chrome.permissions.remove(permission);
    }
  } catch {
    auto.checked = false;
    await chrome.storage.local.remove("threshold");
    alertText("未启用自动接管。");
  } finally {
    auto.disabled = false;
    byID("thresholdRow").hidden = !auto.checked;
  }
});

size.addEventListener("change", async () => {
  if (!auto.checked) return;
  if (!size.validity.valid || !size.value) {
    size.value = (await chrome.storage.local.get("threshold")).threshold || 100;
    return;
  }
  await chrome.storage.local.set({ threshold: size.valueAsNumber });
});

const { threshold } = await chrome.storage.local.get("threshold");
auto.checked = !!threshold && await chrome.permissions.contains(permission);
byID("thresholdRow").hidden = !auto.checked;
size.value = threshold || 100;
const { message } = await chrome.storage.session.get("message");
if (message) {
  alertText(message);
  await chrome.storage.session.remove("message");
  await chrome.action.setBadgeText({ text: "" });
  await chrome.action.setTitle({ title: "Nibble" });
}
observe();
