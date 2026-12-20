#!/usr/bin/env node
// Display-switch regression test for the phone page: headless Chrome loads a web/index.html against a fake Glidepad server that
// replays the synthetic H.264 streams from bench/synth-h264.swift (and JPEGs in ?jpeg=1 mode), then switches the live preview
// between every pair of displays, both directions, and checks that the picture that arrives is the right display's, at the
// right size. Also drops a display from the list while selected (the phone must move on by itself) and brings it back.
// Needs no screen capture or input permission on the Mac. Usage:
//   node bench/display-switch-check.mjs --streams streams.json [--page web/index.html] [--jpeg 1] [--wait 3000]
import { spawn } from 'node:child_process';
import { mkdtempSync, readFileSync } from 'node:fs';
import http from 'node:http';
import crypto from 'node:crypto';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const A = Object.fromEntries(process.argv.slice(2).reduce((a, x, i, v) => x.startsWith('--') ? [...a, [x.slice(2), v[i + 1]]] : a, []));
const here = path.dirname(fileURLToPath(import.meta.url));
const pageFile = A.page || path.join(here, '../web/index.html'), jpegMode = A.jpeg === '1', waitMs = +(A.wait || 3000);
const streams = JSON.parse(readFileSync(A.streams || path.join(here, 'synth-streams.json'), 'utf8'));
const byId = new Map(streams.map(s => [s.id, s]));
import net from 'node:net';
const freePort = () => new Promise(r => { const s = net.createServer(); s.listen(0, '127.0.0.1', () => { const p = s.address().port; s.close(() => r(p)); }); });
const port = await freePort();
const yuv = ([y, cb, cr]) => [1.164 * (y - 16) + 1.596 * (cr - 128), 1.164 * (y - 16) - 0.392 * (cb - 128) - 0.813 * (cr - 128), 1.164 * (y - 16) + 2.017 * (cb - 128)].map(v => Math.max(0, Math.min(255, v)));

// --- fake Glidepad server ---------------------------------------------------------------------------------------------------
let layout = streams.map((s, i) => ({ id: s.id, name: s.name, x: i * 2000, y: 0, w: 1920, h: Math.round(1920 * s.h / s.w), main: i === 0 }));
let jpegs = {};                                  // id -> Buffer, filled from the browser before the page loads
const clients = new Set();
// The page's script is one closure; add a read-only test hook at its end (same for the old and the new page).
const hook = `window.__gp = { st: () => ({ D, selI, mmBmp, bmpId, mmLive, vidOk, mmCv }), sel: (i, d) => mmSelect(i, d) };\n`;
const src = readFileSync(pageFile, 'utf8'), anchor = 'connect();\nrequestWake();\n', at = src.indexOf(anchor);
if (at < 0) throw new Error('page script end not found');
const html = Buffer.from(src.slice(0, at) + hook + src.slice(at));
const srv = http.createServer((q, r) => { r.writeHead(200, { 'content-type': 'text/html' }); r.end(html); });
function frame(buf) { const n = buf.length; const h = n < 126 ? Buffer.from([0x82, n]) : n < 65536 ? Buffer.from([0x82, 126, n >> 8, n & 255]) : (() => { const b = Buffer.alloc(10); b[0] = 0x82; b[1] = 127; b.writeBigUInt64BE(BigInt(n), 2); return b; })(); return Buffer.concat([h, buf]); }
function displaysMsg() { return Buffer.concat([Buffer.from([0x0E]), Buffer.from(JSON.stringify({ displays: layout, cursorDisplay: layout[0]?.id || 0 }))]); }
srv.on('upgrade', (req, sock) => {
  sock.write('HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ' + crypto.createHash('sha1').update(req.headers['sec-websocket-key'] + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').digest('base64') + '\r\n\r\n');
  const c = { sock, sub: 0, h264: false, idx: 0, buf: Buffer.alloc(0) };
  clients.add(c);
  const send = b => { if (!sock.destroyed) sock.write(frame(b)); };
  c.send = send;
  send(displaysMsg());
  const restart = () => { c.idx = 0; };
  sock.on('data', d => {
    c.buf = Buffer.concat([c.buf, d]);
    for (;;) {
      const b = c.buf; if (b.length < 2) return;
      let len = b[1] & 127, o = 2; if (len === 126) { if (b.length < 4) return; len = b.readUInt16BE(2); o = 4; } else if (len === 127) { if (b.length < 10) return; len = Number(b.readBigUInt64BE(2)); o = 10; }
      if (b.length < o + 4 + len) return;
      const mask = b.subarray(o, o + 4), p = Buffer.from(b.subarray(o + 4, o + 4 + len)); for (let i = 0; i < p.length; i++) p[i] ^= mask[i & 3];
      c.buf = b.subarray(o + 4 + len);
      if ((b[0] & 15) === 8) { sock.end(); return; }
      if (p[0] === 0x14 && p.length >= 2) { c.h264 = p[1] === 1; restart(); }
      else if (p[0] === 0x11 && p.length >= 5) { c.sub = p.readUInt32LE(1); restart(); }
      else if (p[0] === 0x09 && p.length >= 5) send(p.subarray(0, 5));
    }
  });
  sock.on('close', () => clients.delete(c)); sock.on('error', () => clients.delete(c));
});
setInterval(() => {
  for (const c of clients) {
    const s = byId.get(c.sub); if (!s || !layout.some(d => d.id === c.sub)) continue;
    if (c.h264 && !jpegMode) {
      if (c.idx >= s.frames.length) c.idx = 0;
      const f = s.frames[c.idx++]; c.send(Buffer.from(f.b64, 'base64'));
    } else if (jpegs[c.sub]) {
      const h = Buffer.alloc(5); h[0] = 0x0F; h.writeUInt32LE(c.sub, 1); c.send(Buffer.concat([h, jpegs[c.sub]]));
    }
  }
}, 33);
await new Promise(r => srv.listen(port, '127.0.0.1', r));

// --- headless Chrome --------------------------------------------------------------------------------------------------------
const tmp = mkdtempSync(path.join(tmpdir(), 'gpds-')), cport = await freePort();
const chrome = spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', ['--headless=new', `--remote-debugging-port=${cport}`, `--user-data-dir=${tmp}`, '--no-first-run', 'about:blank'], { stdio: 'ignore' });
let wsu; for (let i = 0; i < 60 && !wsu; i++) { await new Promise(r => setTimeout(r, 200)); try { wsu = (await (await fetch(`http://127.0.0.1:${cport}/json`)).json()).find(x => x.type === 'page')?.webSocketDebuggerUrl; } catch {} }
const cdp = new WebSocket(wsu); await new Promise(r => cdp.onopen = r);
let mid = 0; const pend = new Map(), exceptions = [];
cdp.onmessage = e => { const m = JSON.parse(e.data); if (m.id && pend.has(m.id)) { pend.get(m.id)(m.result || m.error); pend.delete(m.id); } else if (m.method === 'Runtime.exceptionThrown') exceptions.push(m.params.exceptionDetails.exception?.description || m.params.exceptionDetails.text); };
const send = (method, params = {}) => new Promise(r => { pend.set(++mid, r); cdp.send(JSON.stringify({ id: mid, method, params })); });
const ev = async x => { const r = await send('Runtime.evaluate', { expression: x, returnByValue: true, awaitPromise: true }); return r.result?.value ?? r.exceptionDetails?.exception?.description ?? null; };
await send('Runtime.enable');
// JPEGs of each display's solid colour, made by Chrome itself (the fake server has no encoder).
for (const s of streams) {
  const [r, g, b] = yuv(s.color).map(Math.round);
  const b64 = await ev(`(()=>{const c=document.createElement('canvas');c.width=${s.w};c.height=${s.h};const x=c.getContext('2d');x.fillStyle='rgb(${r},${g},${b})';x.fillRect(0,0,c.width,c.height);return c.toDataURL('image/jpeg',0.8).split(',')[1]})()`);
  jpegs[s.id] = Buffer.from(b64, 'base64');
}
await send('Emulation.setDeviceMetricsOverride', { width: 390, height: 844, deviceScaleFactor: 2, mobile: true });
await send('Page.navigate', { url: `http://127.0.0.1:${port}/${jpegMode ? '?jpeg=1' : ''}` });
await new Promise(r => setTimeout(r, 1500));

// --- checks -----------------------------------------------------------------------------------------------------------------
const sleep = ms => new Promise(r => setTimeout(r, ms));
const expected = s => yuv(s.color);
const nearest = rgb => { let best = null, bd = 1e9; for (const s of streams) for (const e of [expected(s)]) { const d = e.reduce((a, v, i) => a + (v - rgb[i]) ** 2, 0); if (d < bd) { bd = d; best = s.id; } } return best; };
// What the phone is showing now: which display the bitmap belongs to, its size, and the colour at the centre of the canvas.
const probe = () => ev(`(()=>{ const g = __gp.st(); if (!g.mmBmp || g.selI < 0) return null; const c = g.mmCv.getContext('2d'); const d = c.getImageData(Math.floor(g.mmCv.width/2), Math.floor(g.mmCv.height/2), 1, 1).data; return { sel: g.D[g.selI].id, bmpId: g.bmpId, w: g.mmBmp.width || g.mmBmp.displayWidth, h: g.mmBmp.height || g.mmBmp.displayHeight, rgb: [d[0], d[1], d[2]], live: g.mmLive, vidOk: g.vidOk }; })()`);
async function until(id, ms) {        // wait for a frame of display `id` to be on screen with the right colour/size
  const s = byId.get(id), t0 = Date.now(); let last = null;
  while (Date.now() - t0 < ms) {
    last = await probe();
    if (last && last.sel === id && last.bmpId === id && nearest(last.rgb) === id && (jpegMode || (last.w === s.w && last.h === s.h)) && Math.abs(last.w / last.h - s.w / s.h) < 0.01) return { ok: true, ms: Date.now() - t0, last };
    await sleep(40);
  }
  return { ok: false, last };
}
const results = [];
const check = async (label, id) => { const r = await until(id, waitMs); results.push({ label, ok: r.ok, ms: r.ms, last: r.ok ? undefined : r.last }); console.log((r.ok ? 'PASS ' : 'FAIL ') + label + (r.ok ? ` (${r.ms} ms)` : ' ' + JSON.stringify(r.last))); return r.ok; };
const idx = id => ev(`__gp.st().D.findIndex(d => d.id === ${id})`);
const select = async id => { const i = await idx(id), cur = await ev('selI'); if (i < 0) return false; await ev(`__gp.sel(${i}, ${i > cur ? 1 : -1})`); return true; };

console.log(`mode: ${jpegMode ? 'JPEG' : 'H.264'}  page: ${path.basename(pageFile)}`);
await check('initial display', streams[0].id);
const ids = streams.map(s => s.id).filter(id => id !== 5);          // 5 is the resizing stream, covered below
for (const a of ids) for (const b of ids) {
  if (a === b) continue;
  await select(a); if (!(await until(a, waitMs)).ok) { /* settle failures are reported by the next line */ }
  await select(b);
  await check(`${byId.get(a).name} -> ${byId.get(b).name}`, b);
}
await select(5); await check('switch to the display that resizes mid-stream (ends at its final size)', 5);
await select(1); await check('back to Color LCD after the resizing display', 1);

// A display disappears while selected: the phone must move to another display on its own and keep video flowing.
await select(3); await check('before removal: Roku Premiere selected', 3);
layout = layout.filter(d => d.id !== 3); for (const c of clients) c.send(displaysMsg());
await sleep(200);
const mv = await ev('(g => g.selI >= 0 ? g.D[g.selI].id : 0)(__gp.st())');
results.push({ label: 'removed display: phone picks another', ok: typeof mv === 'number' && mv !== 3 && mv !== 0 }); console.log((typeof mv === 'number' && mv !== 3 && mv !== 0 ? 'PASS ' : 'FAIL ') + 'removed display: phone picks another (now ' + mv + ')');
await check('removed display: video flows on the display it moved to', mv);
// ...and it comes back (AirPlay display reconnects).
layout = streams.map((s, i) => ({ id: s.id, name: s.name, x: i * 2000, y: 0, w: 1920, h: Math.round(1920 * s.h / s.w), main: i === 0 })); for (const c of clients) c.send(displaysMsg());
await sleep(200); await select(3); await check('re-added display shows video again', 3);

const bad = results.filter(r => !r.ok);
console.log(`\n${results.length - bad.length}/${results.length} passed` + (exceptions.length ? `\npage exceptions: ${exceptions.join(' | ')}` : ''));
chrome.kill(); srv.close(); process.exit(bad.length ? 1 : 0);
