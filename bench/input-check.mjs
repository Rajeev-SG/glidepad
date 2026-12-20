#!/usr/bin/env node
// Input regression check: while the live screen streams, does input still behave?
// Opens one WebSocket like the phone, subscribes to the main display (none | jpeg | h264), then for --secs:
//   - sends MOVE (0x01) at 125 Hz: 1 pt/step one way for half the run, then back (net zero: the Mac cursor ends where it began)
//   - sends PING (0x09) at 20 Hz and records the round trip
//   - counts cursor-feed frames (0x10) per second (target: <= 30 Hz, and only when the cursor moved)
// and checks the cursor ends where it started (no motion lost or duplicated).
// Usage: node bench/input-check.mjs [--bin bin/glidepad-server] [--stream none|jpeg|h264] [--secs 10] [--env K=V,...]
// No clicks are sent: a click would land on whatever is under the real Mac cursor.
import { spawn } from 'node:child_process';
import path from 'node:path';
import net from 'node:net';
import { fileURLToPath } from 'node:url';
const A = Object.fromEntries(process.argv.slice(2).reduce((a, x, i, v) => x.startsWith('--') ? [...a, [x.slice(2), v[i + 1]]] : a, []));
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const bin = path.resolve(A.bin || path.join(root, 'bin/glidepad-server')), stream = A.stream || 'none', secs = +(A.secs || 10), port = 8801;
const srv = spawn(bin, [], { env: { ...process.env, PORT: String(port), WEB_DIR: path.join(root, 'bench/web'), ...(A.env ? Object.fromEntries(A.env.split(',').map(s => s.split('='))) : {}) }, stdio: A.env && A.env.includes('GP_DEBUG') ? ['ignore', 2, 2] : 'ignore' });
await new Promise(r => setTimeout(r, 1500));
// --busy 1: a window of scrolling text and moving blocks on the Mac so the stream carries real traffic
let ticker = null;
if (A.busy) {
  const tmp = (await import('node:fs')).mkdtempSync(path.join((await import('node:os')).tmpdir(), 'gpin-'));
  ticker = spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', [`--user-data-dir=${tmp}`, `--app=http://127.0.0.1:${port}/ticker.html?busy=1`, '--window-position=60,80', '--window-size=760,520', '--no-first-run'], { stdio: 'ignore' });
  await new Promise(r => setTimeout(r, 3000));
}
// --link KBPS:MS: same throttling proxy as bench.mjs on the server->client direction (cursor feed and pongs share it with the video)
let cport = port;
if (A.link) {
  const [kbps, lat] = A.link.split(':').map(Number); cport = port + 1;
  net.createServer(c => {
    const u = net.connect(port, '127.0.0.1'); c.pipe(u); let free = 0;
    u.on('data', d => { const now = Date.now(); free = Math.max(free, now) + d.length * 8 / kbps; if (free - now > 250) { u.pause(); setTimeout(() => u.resume(), free - now - 150); }
      setTimeout(() => { if (!c.destroyed) c.write(d); }, free - now + lat); });
    u.on('end', () => setTimeout(() => c.end(), Math.max(free - Date.now(), 0) + lat + 20)); c.on('error', () => u.destroy()); u.on('error', () => c.destroy()); c.on('close', () => u.destroy());
  }).listen(cport, '127.0.0.1');
}
const ws = new WebSocket(`ws://127.0.0.1:${cport}/ws`); ws.binaryType = 'arraybuffer';
await new Promise((r, j) => { ws.onopen = r; ws.onerror = j; });
let feed = 0, media = 0, first = null, last = null, rx = 0, display = null;
const rtts = [], pend = new Map(), feedTimes = [];
let rxBytes = 0, parts = [];
ws.onopen2 = null;
ws.onmessage = e => {
  const d0 = e.data; if (typeof d0 === 'string') return;
  const t0 = new Uint8Array(d0, 0, 1)[0];
  if (t0 === 0x0F || t0 === 0x13 || t0 === 0x14 || t0 === 0x17) rxBytes = (rxBytes + d0.byteLength) >>> 0;
  if (t0 === 0x17) { parts.push(new Uint8Array(d0, 2)); if (new Uint8Array(d0, 1, 1)[0] !== 1) return; let n = 0; for (const p of parts) n += p.length; const w = new Uint8Array(n); let o = 0; for (const p of parts) { w.set(p, o); o += p.length } parts = []; return onMsg(w.buffer); }
  onMsg(d0);
};
function onMsg(d) {
  const v = new DataView(d), t = v.getUint8(0);
  if (t === 0x0E && !display) { const j = JSON.parse(new TextDecoder().decode(new Uint8Array(d, 1))); display = (j.displays.find(x => x.main) || j.displays[0]).id; subscribe(); }
  else if (t === 0x10) { feed++; feedTimes.push(performance.now()); const p = [v.getFloat32(1, true), v.getFloat32(5, true)]; first ??= p; last = p; }
  else if (t === 0x0F || t === 0x14) { media++; }
  else if (t === 0x09 && d.byteLength === 5) { const id = v.getUint32(1, true); if (pend.has(id)) { rtts.push(performance.now() - pend.get(id)); pend.delete(id); } }
};
ws.send(new Uint8Array([0x18]));
let sentAck = 0; const ab = new ArrayBuffer(5), av = new DataView(ab);
setInterval(() => { if (rxBytes !== sentAck && ws.readyState === 1) { sentAck = rxBytes; av.setUint8(0, 0x15); av.setUint32(1, rxBytes, true); ws.send(ab); } }, 8);
function subscribe() {
  if (stream === 'none') return;
  if (stream === 'h264') ws.send(new Uint8Array([0x14, 1]));
  const b = new ArrayBuffer(5), dv = new DataView(b); dv.setUint8(0, 0x11); dv.setUint32(1, display, true); ws.send(b);
}
await new Promise(r => setTimeout(r, 2500)); // let the stream spin up
const startX = last ? last[0] : 0; feed = 0; media = 0; first = last = null; feedTimes.length = 0;
const t0 = performance.now(); let n = 0, pid = 0;
const mv = new ArrayBuffer(9), mdv = new DataView(mv); mdv.setUint8(0, 0x01);
const total = Math.round(secs * 125), dir = startX > 1000 ? -1 : 1; // away from the right-hand edge
let moveDone; const moved = new Promise(r => moveDone = r);
const moveT = setInterval(() => { if (n >= total) { clearInterval(moveT); moveDone(); return; } mdv.setFloat32(1, (n++ < total / 2 ? 1 : -1) * dir, true); mdv.setFloat32(5, 0, true); ws.send(mv); }, 8);
const pingT = setInterval(() => { const b = new ArrayBuffer(5), dv = new DataView(b); dv.setUint8(0, 9); dv.setUint32(1, ++pid, true); pend.set(pid, performance.now()); ws.send(b); }, 50);
await moved; clearInterval(pingT);
await new Promise(r => setTimeout(r, 500));
const dur = (performance.now() - t0) / 1000;
const pct = (a, p) => { const s = [...a].sort((x, y) => x - y); return s.length ? +s[Math.min(s.length - 1, Math.floor(p * s.length))].toFixed(2) : null; };
const gaps = feedTimes.slice(1).map((t, i) => t - feedTimes[i]);
console.log(JSON.stringify({ stream, bin: path.basename(path.dirname(path.dirname(bin))) === 'bin' ? 'bin' : path.relative(root, bin), movesSent: n, cursorFeedHz: +(feed / dur).toFixed(1), link: A.link || null, cursorGapMsP50: pct(gaps, .5), cursorGapMsP95: pct(gaps, .95), cursorGapMsMax: gaps.length ? +Math.max(...gaps).toFixed(0) : null, cursorFeedMinGapMs: gaps.length ? +Math.min(...gaps).toFixed(1) : null,
  pingMsP50: pct(rtts, .5), pingMsP95: pct(rtts, .95), pingMsMax: rtts.length ? +Math.max(...rtts).toFixed(1) : null, pingsLost: pend.size, mediaFramesPerSec: +(media / dur).toFixed(1),
  cursorDriftPts: first && last ? +(Math.hypot(last[0] - first[0], last[1] - first[1])).toFixed(2) : null }));
srv.kill(); ticker?.kill(); process.exit(0);
