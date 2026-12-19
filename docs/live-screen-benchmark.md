# Live screen: benchmark and attempt log

Harness: `bench/bench.mjs`. The "phone" is a client page (`bench/web/client.html`) that subscribes like the real page, decodes each frame and reads a millisecond counter out of it. A Chrome window on the Mac (`bench/web/ticker.html`) draws that counter as 16 black/white cells, so latency = Mac clock now minus the counter in the decoded frame (capture + encode + socket + decode; the ticker's own paint time, up to one frame, is included). The ticker window is always changing, so this is a worst case for send-on-change. Server CPU is `ps` CPU time over the run.

Machine: mac-m5, one 1352x878 point display (the ticker's), 15 s runs. Two clients:

- **Headless Chrome on the Mac** (loopback, a proxy for quick iteration).
- **Chrome on a real Android device over adb.** The only Android device reachable during this work was a Galaxy Tab A 10.1 (SM-T515, Android 11, an older and slower SoC than a current phone), over a USB `adb reverse` tunnel. The Samsung phone was not reachable. Treat the tablet's absolute numbers as a pessimistic proxy for a phone, and its latency as indicative only (clock synced to the Mac over CDP, +-few ms; pixel readback sampled every 250 ms).

## Results

Minimap path, ticker running (busy screen). "Shown" = frames actually decoded and drawn (the page keeps only the latest while a decode is in flight).

| Client | Path | Shown fps | KB/s | Decode ms p50 / p95 | Glass-to-glass ms p50 / p95 | Server CPU |
|---|---|---|---|---|---|---|
| Mac headless Chrome | Baseline JPEG (1440 px, q0.72, 3 fps) | 3.4 | 440 | 2.9 / 3.2 | 39-55 / 47-63 | 1.8% |
| Mac headless Chrome | Tuned JPEG (1280 px, q0.6, 33 ms) | 28-29 | 2500 | 1.7 / 1.8 | 34 / 62 | 7.6% |
| Mac headless Chrome | H.264 (1280-1440 px, 6 Mbps cap) | 56 | ~115 | 0.8 / 1.4 | 26-38 / 43-66 | 2.3% |
| Android Chrome (Tab A) | Baseline JPEG | 3.3 | 440 | 38-44 / 52-58 | 284-299 / 332-340 | 1.8% |
| Android Chrome (Tab A) | Tuned JPEG | 10.5-13.1 (29 received) | 950-1180 | 30-34 / 55-60 | 227-239 / 280-286 | 7.5% |
| Android Chrome (Tab A) | H.264 | 54.7-56.0 (55 received) | ~120 | 15.6-19.3 / 41-62 | 155-157 / 197-318 | 3.4% |

Idle (static screen, one subscriber): server CPU 1.8% baseline, 7.3% with a flat 33 ms poll, 2.5% with the adaptive poll that shipped.

The ticker is mostly black, so H.264 bytes/s understate a busy desktop; the encoder is capped at 6 Mbps average (`H264_KBPS`).

On the tablet the glass-to-glass figures are dominated by something outside the pipeline (the 3 fps baseline already shows ~290 ms there, against ~50 ms on the Mac), so compare the rows with each other, not with the Mac. Frame rate and decode time are the trustworthy device numbers.

Typing-zoom strip (JPEG only, unchanged format): about 6.7 fps before, 8-15 fps after, depending on how much of the strip changes. Not a clean A/B.

## Attempt log

| # | Change | Result | Kept |
|---|---|---|---|
| 0 | Baseline: 150 ms timer, capture every 2nd tick, 1440 px, q0.72 | 3.4 fps, 440 KB/s, 1.8% CPU | n/a |
| 1 | Timer 33 ms, capture every tick (env knobs `THUMB_MS`, `THUMB_EVERY`, `THUMB_W`, `THUMB_Q`) | 29.7 fps, 3.9 MB/s, 9.1% CPU | yes |
| 2 | Timer 16 ms | 28.7 fps, 9.6% CPU, worse latency (SCScreenshotManager tops out near 30/s) | no |
| 3 | q0.6 at 1440 px | 29.5 fps, 3.2 MB/s | partly |
| 4 | 1080 px, q0.6 | 29.7 fps, 2.2 MB/s, 6.3% CPU | no: too soft for the landscape preview |
| 5 | 960 px, q0.55 | 29.3 fps, 1.7 MB/s | no: too soft |
| 6 | 50 ms timer, 1080 px | 19.9 fps, 1.4 MB/s | no |
| 7 | Shipped JPEG defaults: 33 ms, 1280 px, q0.6 | 27.6-28.8 fps, 2.5 MB/s | yes |
| 8 | Idle backoff: after 8 unchanged captures poll at 1/6 rate until the picture changes | idle CPU 7.3% -> 2.5%, busy fps unchanged | yes |
| 9 | H.264: SCStream (NV12, 60 fps) -> VideoToolbox (Main) -> WebCodecs | 55 fps, but decode-to-output 105-110 ms | no: decoder holds ~6 frames |
| 10 | Baseline profile instead of Main | still 105-113 ms | no gain (reverted to Baseline anyway for simplicity) |
| 11 | Rewrite the SPS to add VUI `max_num_reorder_frames = 0` (VideoToolbox emits none) | decode-to-output 105 ms -> 0.9 ms, 56 fps | yes |
| 12 | H.264 width 960 / 1136 / 1280 / 1352 / 1440, bitrate 20 Mbps, 30 fps | all ~56 fps (or 29 at 30 fps); 20 Mbps changed nothing on this content | width 1440 default, bitrate 6 Mbps |

"Dirty-region capture" was not tried: ScreenCaptureKit's per-frame dirty rects are only available on the streaming API, which the H.264 path already uses (it delivers frames only when the screen changes).

## Weak link, busy screen, input and CPU (follow-up)

Everything below uses the Mac headless-Chrome client; no Android device was used for it (the tablet was withdrawn, the S25 is not reachable over adb from mac-m5). The ticker window also paints scrolling text and moving blocks (`--busy 1`) so the encoder has real work: H.264 then runs at ~5 Mbps and JPEG at ~27 Mbps. Weak links are **emulated**: `--link KBPS:MS` puts a throttling TCP proxy (rate limit, delay, back-pressure) between the client and the server. This is not a real Wi-Fi or tailnet measurement. Reproduce with `bench/matrix.sh`.

| Path | Link | Shown fps | KB/s | Glass-to-glass p50 / p95 ms | Stalls >150 ms / >300 ms | Server CPU |
|---|---|---|---|---|---|---|
| Baseline JPEG (3 fps settings) | clean | 3.3 | 622 | 41 / 49 | 48 / 25 (it is a 3 fps feed) | 1.9% |
| Tuned JPEG | clean | 26.2 | 3371 | 30 / 66 | 0 / 0 | 8.4% |
| H.264 | clean | 54.1 | 589 | 40 / 45 | 3 / 0 | 3.1% |
| Baseline JPEG | 8 Mbps, 40 ms | 3.3 | 614 | 280 / 290 | 48 / 23 | 1.8% |
| Tuned JPEG | 8 Mbps, 40 ms | 7.4 | 964 | 932 / 1010 | 4 / 0 | 8.3% |
| H.264 | 8 Mbps, 40 ms | 53.9 | 586 | 83 / 154 | 2 / 0 | 3.1% |
| Baseline JPEG | 3 Mbps, 80 ms | 1.8 | 339 | 1862 / 1992 | 26 / 26 | 2.0% |
| Tuned JPEG | 3 Mbps, 80 ms | 2.7 | 356 | 1231 / 1896 | 40 / 40 | 8.5% |
| H.264 | 3 Mbps, 80 ms | 7-8 or ~50, depending on the run (one run in the matrix delivered nothing) | 190-310 | 280-480 p95 (when running) | many | 3% |

Reading it: at 8 Mbps the tuned JPEG feed cannot keep up (7 fps, ~1 s old) while H.264 is unaffected. At 3 Mbps (below H.264's ~5 Mbps appetite) nothing is good; H.264 degrades to a few fps with sub-second latency and no multi-second freezes, but it is **not stable there**: repeated runs landed at 7-8 fps in two cases, ~50 fps in a third, and one matrix run delivered no frames at all. I did not find the cause of the zero-frame run. Treat 3 Mbps H.264 as unresolved.

What the server now does on a slow link (added in this follow-up, after a first version let frames queue for seconds): the phone acks frames (`0x15`), the Mac caps frames in flight (JPEG: 2; video: about 0.3 s of the acknowledged rate, floor 48 KB), drops the rest, asks for a fresh keyframe and lowers the encoder bitrate 30% per 2 s (floor 600 kbps), recovering 15% per 2 s after 4 s of calm. JPEG drops force the next capture even if the screen then stops changing.

### Input is not regressed

`bench/input-check.mjs` opens a WebSocket like the phone, subscribes to the main display, sends 1250 MOVE messages at 125 Hz (+1 pt for half the run, then back), pings at 20 Hz and counts cursor-feed frames. Old = `origin/main` binary, built separately. No clicks were sent (a click would land on the real Mac cursor), so click ordering was not exercised end to end.

| Server | Stream | Cursor feed | Min gap | Ping p50 / p95 / max | Cursor drift after the round trip |
|---|---|---|---|---|---|
| origin/main | JPEG 3.4 fps | 29.0 Hz | 28.3 ms | 0.18 / 0.31 / 0.6 ms | 1 pt |
| this PR | JPEG 29 fps | 28.9 Hz | 28.4 ms | 0.16 / 0.26 / 0.5 ms | 4 pt |
| this PR | H.264 ~50 fps | 29.0 Hz | 28.3 ms | 0.19 / 0.31 / 0.4 ms | 2 pt |

Motion coalescing and click-flush live in the page (`sendMove`, `flushNow`, lines ~498-545 of `web/index.html`). This PR does not touch them: `git diff origin/main -- web/index.html` has no hunks in that range.

### Mac CPU while streaming

`ps` CPU time of the server over the run, busy screen: baseline JPEG 1.9%, tuned JPEG 8.4%, H.264 3.1% (idle screen: 1.8% / 2.5% / near 0%). `powermetrics` needs a password here, so there is no energy figure.

## Not measured

- A real Wi-Fi or tailnet (`tailscale serve`) run on a phone. The tablet could not join the Mac's Wi-Fi or reach the tailnet (no Tailscale app) and was then withdrawn from testing; the S25 was not reachable over adb. The weak-link table above is an emulation on the Mac.
- The installed (home-screen) web app on any device.
- Click ordering end to end (see above).
- Earlier note on stalls: loopback and USB runs never exercised TCP head-of-line blocking on their own. Evidence that H.264 plateaus on TCP: none, since it ran at the capture rate (~56 fps), so step 3 (WebRTC/UDP) was not started.
- Mac energy (needs `powermetrics`/sudo); CPU % is the proxy.
- The Samsung phone itself, and the installed home-screen web app (the tablet runs the harness page in a Chrome tab, not the installed app).
