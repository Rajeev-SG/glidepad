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
import net from 'node:net';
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
const TX = 60, TY = 80, TW = 760, TH = A.busy ? 520 : 140;
if (!A.idle) run(CHROME, [`--user-data-dir=${tmp}/ticker`, `--app=http://127.0.0.1:${port}/ticker.html${A.busy ? '?busy=1' : ''}`, `--window-position=${TX},${TY}`, `--window-size=${TW},${TH}`, '--no-first-run', '--disable-background-timer-throttling', '--disable-renderer-backgrounding', '--disable-backgrounding-occluded-windows']);
await new Promise(r => setTimeout(r, 3000));

// Client: headless Chrome driven over CDP.
// --link KBPS:LATENCY_MS : emulate a weak link between server and client with a throttling TCP proxy (server->client
// direction rate-limited, delayed, with back-pressure like a real socket). Chrome's own throttling skips WebSockets.
let cliPort = port;
if (A.link) {
  const [kbps, lat] = A.link.split(':').map(Number); cliPort = port + 1;
  const proxy = net.createServer(c => {
    const u = net.connect(port, '127.0.0.1'); c.pipe(u);
    let free = 0; // earliest time the link is free (ms epoch)
    const out = []; let pumping = false;
    const drain = () => {
      while (out.length && out[0][0] <= Date.now()) { const [, d] = out.shift(); if (!c.destroyed) c.write(d); }
      if (out.length) setTimeout(drain, Math.max(1, out[0][0] - Date.now())); else pumping = false;
    };
    u.on('data', d => {
      const now = Date.now(); free = Math.max(free, now) + d.length * 8 / kbps;
      if (free - now > 250) { u.pause(); setTimeout(() => u.resume(), free - now - 150); }
      out.push([free + lat, d]); // one FIFO + one timer: separate setTimeouts can fire out of order within a millisecond
      if (!pumping) { pumping = true; setTimeout(drain, 0); }
    });
    u.on('end', () => setTimeout(() => c.end(), Math.max(free - Date.now(), 0) + lat + 20)); c.on('error', () => u.destroy()); u.on('error', () => c.destroy()); c.on('close', () => u.destroy());
  }).listen(cliPort, '127.0.0.1'); kids.push({ kill() { proxy.close(); } }); // loopback only: the server trusts loopback callers
}
const cport = 9300 + Math.floor(Math.random() * 500);
const q = new URLSearchParams({ v: String(Date.now()), mode, secs: String(secs), codec, aspect: A.aspect || '4', ...(mode === 'zoom' ? { tele: A.tele || '0.04,0.07' } : {}) });
// --android SERIAL: run the same client page in Chrome on a real Android device over adb (USB reverse tunnel, no settings changed).
const dev = A.android, adb = (...a) => execFileSync('adb', ['-s', dev, ...a]).toString();
if (dev) {
  if (!A.url) adb('reverse', `tcp:${cliPort}`, `tcp:${cliPort}`); adb('forward', `tcp:${cport}`, 'localabstract:chrome_devtools_remote');
  // --url https://host:port : load the page from the real tailnet (tailscale serve) instead of the USB tunnel
  adb('shell', `am start -a android.intent.action.VIEW -d '${A.url ? A.url.replace(/\/$/, '') : `http://localhost:${cliPort}`}/client.html?${q}' -p com.android.chrome`);
} else run(CHROME, ['--headless=new', `--remote-debugging-port=${cport}`, `--user-data-dir=${tmp}/client`, '--no-first-run', 'about:blank']);
let wsurl, pageId;
for (let i = 0; i < 60 && !wsurl; i++) {
  await new Promise(r => setTimeout(r, 200));
  try { const t = await (await fetch(`http://127.0.0.1:${cport}/json`)).json(); const pg = dev ? t.find(x => x.type === 'page' && x.url.includes('client.html') && x.url.includes(q.get('v'))) : t.find(x => x.type === 'page'); wsurl = pg?.webSocketDebuggerUrl; pageId = pg?.id; } catch {}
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
if (!dev) await send('Page.navigate', { url: `http://127.0.0.1:${cliPort}/client.html?${q}` });
else if (A.url) await new Promise(r => setTimeout(r, 1500)); // the intent already opened this URL on the phone; navigating the same tab again hung on the S25
await new Promise(r => setTimeout(r, (secs + 2) * 1000));
const cpu1 = cpu(), t1 = Date.now();
const res = await send('Runtime.evaluate', { expression: 'JSON.stringify(window.R)', returnByValue: true });
const R = JSON.parse(res.result.value);
const pct = (a, p) => { if (!a.length) return null; const s = [...a].sort((x, y) => x - y); return +s[Math.min(s.length - 1, Math.floor(p * s.length))].toFixed(1); };
const out = {
  label, mode, codec, secs, recvFps: +((R.recv || R.frames) / secs).toFixed(1), fps: +(R.frames / secs).toFixed(1), kbPerSec: Math.round(R.bytes / secs / 1024), kbPerFrame: R.frames ? Math.round(R.bytes / R.frames / 1024) : 0,
  decodeMsP50: pct(R.decodeMs, .5), decodeMsP95: pct(R.decodeMs, .95),
  g2gMsP50: pct(R.latMs, .5), g2gMsP95: pct(R.latMs, .95), g2gSamples: R.latMs.length,
  stalls150: R.gaps.filter(g => g > 150).length, stalls300: R.gaps.filter(g => g > 300).length, link: A.link || null, busy: !!A.busy, gapMsP95: pct(R.gaps, .95), gapMsMax: R.gaps.length ? +Math.max(...R.gaps).toFixed(0) : null,
  serverCpuPct: +(100 * (cpu1 - cpu0) / ((t1 - t0) / 1000)).toFixed(1), err: R.err, display: R.display && { w: R.display.w, h: R.display.h }, dbg: { cal: R.cal, lastV: R.lastV, size: R.size, dropQ: R.dropQ, dropK: R.dropK, keys: R.keys, derr: R.derr, log: R.log },
};
console.log(JSON.stringify(out));
if (A.json) writeFileSync(A.json, JSON.stringify(out, null, 2));
if (!out.frames && !R.frames) console.error(slog.slice(-500));
if (A.debug) console.error(slog.split('\n').filter(l => l.includes('bitrate') || (l.includes('flow') && Math.random() < 0.05)).join('\n'));
if (dev) { try { await fetch(`http://127.0.0.1:${cport}/json/close/${pageId}`); adb('shell', 'input', 'keyevent', 'KEYCODE_BACK'); if (!A.url) adb('reverse', '--remove', `tcp:${cliPort}`); adb('forward', '--remove', `tcp:${cport}`); } catch {} }
stopAll(); process.exit(0);
