#!/usr/bin/env node
// 并发下载器：manifest.json -> root；断点续传/多源回退/挂起重连/md5；同时写 .status.json 供宿主渲染进度
import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";

const args = process.argv.slice(2);
const manifestPath = args[0];
const threads = Number(args[1] || 8);
const IDLE_RAW = Number(args[2]);
const IDLE_MS = Number.isFinite(IDLE_RAW) && IDLE_RAW >= 5000 ? IDLE_RAW : 45000;
if (!manifestPath) { console.error("usage: node dl.mjs <manifest.json> [threads] [idleMs]"); process.exit(2); }
const statusPath = manifestPath + ".status.json";
const resultPath = manifestPath.replace(/\.json$/, "") + ".result.json";
const man = JSON.parse(fs.readFileSync(manifestPath, "utf8").replace(/^\uFEFF/, ""));
const root = man.root;
const items = man.items || [];
const total = items.reduce((s, x) => s + (x.size || 0), 0);

let completedBytes = 0, okCount = 0, skipCount = 0, failCount = 0, retryCount = 0, inflight = 0;
const activeBytes = new Map();
function progress() { let a = 0; for (const v of activeBytes.values()) a += v; return completedBytes + a; }
const failures = [];
const t0 = Date.now();

function writeStatus(done) {
  const s = { ts: Date.now(), doneBytes: progress(), total, ok: okCount, skip: skipCount, fail: failCount, retry: retryCount, inflight, done: !!done, elapsed: (Date.now() - t0) / 1000 };
  try { fs.writeFileSync(statusPath, JSON.stringify(s)); } catch {}
}
function onCrash(e) {
  try { fs.appendFileSync(statusPath + ".crash", (e && e.stack ? e.stack : String(e)) + "\n"); } catch {}
  try { fs.writeFileSync(resultPath, JSON.stringify({ total, doneBytes: progress(), ok: okCount, skip: skipCount, fail: failCount, retry: retryCount, failures: failures.slice(0, 200), crashed: true }, null, 2)); } catch {}
  process.exit(1);
}
process.on("uncaughtException", onCrash);
process.on("unhandledRejection", onCrash);

const timer = setInterval(() => writeStatus(false), 500);
writeStatus(false);

async function fetchTo(url, dest, expectSize, expectMd5, key) {
  const part = dest + ".part";
  let have = 0;
  try { have = fs.statSync(part).size; } catch {}
  const headers = {};
  if (have > 0) headers["Range"] = "bytes=" + have + "-";
  const ac = new AbortController();
  let idleTimer = null;
  const resetIdle = () => { if (idleTimer) clearTimeout(idleTimer); idleTimer = setTimeout(() => { try { ac.abort(); } catch {} }, IDLE_MS); };
  let out = null;
  try {
    resetIdle();
    const res = await fetch(url, { headers, signal: ac.signal });
    if (res.status === 404) return "404";
    if (res.status !== 200 && res.status !== 206) return "http" + res.status;
    const append = have > 0 && res.status === 206;
    if (!append) have = 0;
    let n = have;
    fs.mkdirSync(path.dirname(dest), { recursive: true });
    out = fs.createWriteStream(part, { flags: append ? "a" : "w", highWaterMark: 4 * 1024 * 1024 });
    const hash = crypto.createHash("md5");
    for await (const chunk of res.body) {
      resetIdle();
      if (!out.write(chunk)) { await new Promise(r => out.once("drain", r)); }
      hash.update(chunk);
      n += chunk.length;
      activeBytes.set(key, n);
    }
    await new Promise(r => out.end(r));
    out = null;
    if (expectSize && n !== expectSize) { try { fs.unlinkSync(part); } catch {} return "size"; }
    if (expectMd5 && have === 0) {
      const got = hash.digest("hex");
      if (got !== expectMd5) { try { fs.unlinkSync(part); } catch {}; return "md5"; }
    }
    fs.renameSync(part, dest);
    return "ok";
  } catch (e) {
    try { if (out) await new Promise(r => out.end(r)); } catch {}
    activeBytes.delete(key);
    try { fs.appendFileSync(statusPath + ".err", url + " || " + dest + " || " + (e && e.message ? e.message : String(e)) + "\n"); } catch {}
    return "stall";
  } finally {
    if (idleTimer) clearTimeout(idleTimer);
  }
}

let idx = 0;
async function worker() {
  while (true) {
    const i = idx++;
    if (i >= items.length) return;
    const it = items[i];
    try {
    const dest = path.join(root, it.path);
    try {
      if (fs.existsSync(dest) && (!it.size || fs.statSync(dest).size === it.size)) {
        skipCount++; completedBytes += it.size || 0; continue;
      }
    } catch {}
    let ok = false;
    inflight++;
    for (const u of it.urls) {
      for (let attempt = 1; attempt <= 4; attempt++) {
        let r = "err";
        try { r = await fetchTo(u, dest, it.size, it.md5, i); } catch (e) { r = "err"; }
        if (r === "ok") { ok = true; break; }
        if (r === "404") break;
        retryCount++;
        await new Promise(x => setTimeout(x, 1000));
      }
      if (ok) break;
    }
    inflight--;
    if (ok) { okCount++; completedBytes += it.size || 0; } else { failCount++; failures.push(it.path); }
    activeBytes.delete(i);
    } catch (e) {
      failCount++;
      failures.push(it.path);
      activeBytes.delete(i);
      try { fs.appendFileSync(statusPath + ".err", it.path + " || item || " + (e && e.message ? e.message : String(e)) + "\n"); } catch {}
    }
  }
}

await Promise.all(Array.from({ length: Math.max(1, Math.min(32, threads)) }, () => worker()));
clearInterval(timer);
writeStatus(true);
const summary = { total, doneBytes: progress(), ok: okCount, skip: skipCount, fail: failCount, retry: retryCount, failures: failures.slice(0, 200), seconds: (Date.now() - t0) / 1000 };
fs.writeFileSync(resultPath, JSON.stringify(summary, null, 2));
console.log("DONE ok=" + okCount + " skip=" + skipCount + " fail=" + failCount + " retry=" + retryCount + " sec=" + summary.seconds.toFixed(0));
process.exit(failCount > 0 ? 1 : 0);
