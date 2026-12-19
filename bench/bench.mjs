#!/usr/bin/env node
// Glidepad live-screen benchmark. Usage: node bench/bench.mjs [--mode thumb|zoom] [--secs 20] [--port 8799] [--label x] [--json out.json]
// Needs a built ./bin/glidepad-server (Screen Recording granted to the terminal/app running this).
// Measures, over a real WebSocket + real decode in headless Chrome: frames/s, bytes/s, decode ms, glass-to-glass ms
// (a visible ms-counter window on the Mac, read back out of each decoded frame), and server CPU.
import { spawn, execFileSync } from 'node:child_process';
import { mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
const A = Object.fromEntries(process.argv.slice(2).reduce((a, x, i, v) => x.startsWith('--') ? [...a, [x.slice(2), v[i + 1]]] : a, []));
const mode = A.mode || 'thumb', secs = +(A.secs || 20), port = +(A.port || 8799), label = A.label || 'run', codec = A.codec || 'jpeg';
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const CHROME = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const tmp = mkdtempSync(path.join(tmpdir(), 'gpbench-'));
const kids = [];
const run = (c, a, o = {}) => { const p = spawn(c, a, { stdio: 'ignore', ...o }); kids.push(p); return p; };
const stopAll = () => kids.forEach(p => { try { p.kill('SIGTERM'); } catch {} });
process.on('exit', stopAll);

const env = { ...process.env, PORT: String(port), WEB_DIR: path.join(root, 'bench/web'), ...(A.env ? Object.fromEntries(A.env.split(',').map(s => s.split('='))) : {}) };
const srv = spawn(path.join(root, 'bin/glidepad-server'), [], { env, stdio: ['ignore', 'pipe', 'pipe'] });
kids.push(srv);
let slog = ''; srv.stdout.on('data', d => slog += d); srv.stderr.on('data', d => slog += d);
await new Promise(r => setTimeout(r, 1500));
const cpu = () => { const t = execFileSync('ps', ['-o', 'cputime=', '-p', String(srv.pid)]).toString().trim(); const [m, s] = t.split(':'); return +m * 60 + +s; };

// Ticker window: headed Chrome, small, top-left of the main display.
const TX = 60, TY = 80, TW = 760, TH = 140;
if (!A.idle) run(CHROME, [`--user-data-dir=${tmp}/ticker`, `--app=http://127.0.0.1:${port}/ticker.html`, `--window-position=${TX},${TY}`, `--window-size=${TW},${TH}`, '--no-first-run', '--disable-background-timer-throttling', '--disable-renderer-backgrounding', '--disable-backgrounding-occluded-windows']);
await new Promise(r => setTimeout(r, 3000));

// Client: headless Chrome driven over CDP.
const cport = 9300 + Math.floor(Math.random() * 500);
const q = new URLSearchParams({ mode, secs: String(secs), codec, aspect: A.aspect || '4', ...(mode === 'zoom' ? { tele: A.tele || '0.04,0.07' } : {}) });
// --android SERIAL: run the same client page in Chrome on a real Android device over adb (USB reverse tunnel, no settings changed).
const dev = A.android, adb = (...a) => execFileSync('adb', ['-s', dev, ...a]).toString();
if (dev) {
  adb('reverse', `tcp:${port}`, `tcp:${port}`); adb('forward', `tcp:${cport}`, 'localabstract:chrome_devtools_remote');
  adb('shell', `am start -a android.intent.action.VIEW -d 'http://localhost:${port}/client.html?${q}' -p com.android.chrome`);
} else run(CHROME, ['--headless=new', `--remote-debugging-port=${cport}`, `--user-data-dir=${tmp}/client`, '--no-first-run', 'about:blank']);
let wsurl, pageId;
for (let i = 0; i < 60 && !wsurl; i++) {
  await new Promise(r => setTimeout(r, 200));
  try { const t = await (await fetch(`http://127.0.0.1:${cport}/json`)).json(); const pg = dev ? t.find(x => x.type === 'page' && x.url.includes('client.html')) : t.find(x => x.type === 'page'); wsurl = pg?.webSocketDebuggerUrl; pageId = pg?.id; } catch {}
}
if (!wsurl) throw new Error('no CDP');
const cdp = new WebSocket(wsurl); await new Promise(r => cdp.onopen = r);
let id = 0; const pend = new Map();
cdp.onmessage = e => { const m = JSON.parse(e.data); if (m.id && pend.has(m.id)) { pend.get(m.id)(m.result); pend.delete(m.id); } };
const send = (method, params = {}) => new Promise((r, j) => { const n = ++id; pend.set(n, r); setTimeout(() => { if (pend.has(n)) { pend.delete(n); j(new Error('CDP timeout ' + method)); } }, 15000); cdp.send(JSON.stringify({ id, method, params })); });
const cpu0 = cpu(), t0 = Date.now();
if (dev) { // sync the device clock to the Mac's (the ticker is Mac time): best of 30 CDP round trips
  let best = { rtt: 1e9, off: 0 };
  for (let i = 0; i < 30; i++) { const a = Date.now(); const r = await send('Runtime.evaluate', { expression: 'Date.now()', returnByValue: true }); const b = Date.now(); if (b - a < best.rtt) best = { rtt: b - a, off: (a + b) / 2 - r.result.value }; }
  await send('Runtime.evaluate', { expression: `window.OFFSET=${best.off}` }); console.error(`clock sync rtt ${best.rtt} ms`);
}
if (!dev) await send('Page.navigate', { url: `http://127.0.0.1:${port}/client.html?${q}` });
await new Promise(r => setTimeout(r, (secs + 2) * 1000));
const cpu1 = cpu(), t1 = Date.now();
const res = await send('Runtime.evaluate', { expression: 'JSON.stringify(window.R)', returnByValue: true });
const R = JSON.parse(res.result.value);
const pct = (a, p) => { if (!a.length) return null; const s = [...a].sort((x, y) => x - y); return +s[Math.min(s.length - 1, Math.floor(p * s.length))].toFixed(1); };
const out = {
  label, mode, codec, secs, recvFps: +((R.recv || R.frames) / secs).toFixed(1), fps: +(R.frames / secs).toFixed(1), kbPerSec: Math.round(R.bytes / secs / 1024), kbPerFrame: R.frames ? Math.round(R.bytes / R.frames / 1024) : 0,
  decodeMsP50: pct(R.decodeMs, .5), decodeMsP95: pct(R.decodeMs, .95),
  g2gMsP50: pct(R.latMs, .5), g2gMsP95: pct(R.latMs, .95), g2gSamples: R.latMs.length,
  gapMsP95: pct(R.gaps, .95), gapMsMax: R.gaps.length ? +Math.max(...R.gaps).toFixed(0) : null,
  serverCpuPct: +(100 * (cpu1 - cpu0) / ((t1 - t0) / 1000)).toFixed(1), err: R.err, display: R.display && { w: R.display.w, h: R.display.h }, dbg: { cal: R.cal, lastV: R.lastV, size: R.size },
};
console.log(JSON.stringify(out));
if (A.json) writeFileSync(A.json, JSON.stringify(out, null, 2));
if (!out.frames && !R.frames) console.error(slog.slice(-500));
if (dev) { try { await fetch(`http://127.0.0.1:${cport}/json/close/${pageId}`); adb('shell', 'input', 'keyevent', 'KEYCODE_BACK'); adb('reverse', '--remove', `tcp:${port}`); adb('forward', '--remove', `tcp:${cport}`); } catch {} }
stopAll(); process.exit(0);
