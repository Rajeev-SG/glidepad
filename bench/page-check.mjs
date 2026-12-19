#!/usr/bin/env node
// Loads the real web/index.html in headless Chrome against a local server and reports which decode path the minimap used.
// Usage: node bench/page-check.mjs [--query ?jpeg=1] [--shot out.png]   (port 8799, server started by this script)
import { spawn } from 'node:child_process';
import { mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const A = Object.fromEntries(process.argv.slice(2).reduce((a, x, i, v) => x.startsWith('--') ? [...a, [x.slice(2), v[i + 1]]] : a, []));
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..'), tmp = mkdtempSync(path.join(tmpdir(), 'gppage-'));
const kids = [], port = 8799;
const srv = spawn(path.join(root, 'bin/glidepad-server'), [], { env: { ...process.env, PORT: String(port), WEB_DIR: path.join(root, 'web') }, stdio: 'ignore' }); kids.push(srv);
await new Promise(r => setTimeout(r, 1500));
const cport = 9800 + Math.floor(Math.random() * 100);
kids.push(spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', ['--headless=new', `--remote-debugging-port=${cport}`, `--user-data-dir=${tmp}`, '--no-first-run', 'about:blank'], { stdio: 'ignore' }));
let ws; for (let i = 0; i < 50 && !ws; i++) { await new Promise(r => setTimeout(r, 200)); try { ws = (await (await fetch(`http://127.0.0.1:${cport}/json`)).json()).find(x => x.type === 'page')?.webSocketDebuggerUrl; } catch {} }
const c = new WebSocket(ws); await new Promise(r => c.onopen = r);
let id = 0; const p = new Map(); const logs = [], types = {};
c.onmessage = e => { const m = JSON.parse(e.data); if (m.id && p.has(m.id)) { p.get(m.id)(m.result); p.delete(m.id); } else if (m.method === 'Network.webSocketFrameReceived') { const t = Buffer.from(m.params.response.payloadData, 'base64')[0]; types[t] = (types[t] || 0) + 1; } else if (m.method === 'Runtime.exceptionThrown') logs.push(m.params.exceptionDetails.text + ' ' + (m.params.exceptionDetails.exception?.description || '')); };
const send = (method, params = {}) => new Promise(r => { p.set(++id, r); c.send(JSON.stringify({ id, method, params })); });
await send('Runtime.enable'); await send('Network.enable');
await send('Emulation.setDeviceMetricsOverride', { width: 390, height: 844, deviceScaleFactor: 2, mobile: true });
await send('Page.navigate', { url: `http://127.0.0.1:${port}/${A.query || ''}` });
await new Promise(r => setTimeout(r, 6000));
const ev = async x => { const r = await send('Runtime.evaluate', { expression: x, returnByValue: true }); return r.result?.value ?? r.exceptionDetails?.exception?.description ?? null; };
const out = { framesByType: types, note: '0x14=H.264 video, 0x0F=JPEG thumbnail, 0x10=cursor', exceptions: logs };
console.log(JSON.stringify(out));
if (A.shot) writeFileSync(A.shot, Buffer.from((await send('Page.captureScreenshot', { format: 'png' })).data, 'base64'));
kids.forEach(k => k.kill()); process.exit(0);
