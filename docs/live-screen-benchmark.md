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

| Path | Link | Shown fps | KB/s | Glass-to-glass p50 / p95 ms | Stalls >150 ms | Server CPU |
|---|---|---|---|---|---|---|
| Baseline JPEG (3 fps settings) | clean | 3.3 | 626 | 71 / 208 | 49 (a 3 fps feed) | 1.9% |
| Tuned JPEG | clean | 26.6 | 3467 | 56 / 163 | 4 | 9.9% |
| H.264 | clean | 56.7 | 694 | 41 / 50 | 0 | 4.4% |
| Baseline JPEG | 8 Mbps, 40 ms | 2.3 | 439 | 350 / 731 | 34 | 2.7% |
| Tuned JPEG | 8 Mbps, 40 ms | 5.1 | 669 | 231 / 710 | 67 | 8.8% |
| H.264 | 8 Mbps, 40 ms | 51.1 | 405 | 89 / 155 | 0 | 4.0% |
| Baseline JPEG | 3 Mbps, 80 ms | 1.1 | 213 | 780 / 1230 | 16 | 2.5% |
| Tuned JPEG | 3 Mbps, 80 ms | 2.1 | 266 | 542 / 841 | 30 | 8.6% |
| H.264 | 3 Mbps, 80 ms | 45.7 | 243 | 126 / 265 | 1 | 3.4% |

Single 15 s runs of the final build (`/tmp/matrix7.jsonl`, `bench/matrix.sh`). Reading it: a tuned JPEG frame of this busy screen is ~130 KB, so JPEG is bandwidth-bound on both links (about 5 fps at 8 Mbps, 2 fps at 3 Mbps) while H.264 holds 46-51 fps with p50 under 130 ms and almost no stalls. The latencies in this table include the emulated 40 ms or 80 ms one-way delay.

What the server does on a slow link (flow control, per phone). Media (JPEG frames, H.264 frames) is cut into 2 KB chunks (`0x17`) and sent ack-clocked: the page sends a cumulative byte count (`0x15`) every 8 ms, the Mac keeps in-flight media bytes under a window of about 1.08 x the best recent delivery rate x (path RTT + 10 ms), with a startup phase (2x) and a short ProbeRTT every 5 s so the RTT estimate is the path and not our own queue. Cursor frames and pongs are written straight to the socket, so they wait behind at most one window of media (the BDP) instead of a queue of whole frames. Per viewer, the encoder asks before encoding each frame: keyframe, delta or skip. A viewer with no room is skipped **before encoding**, so no encoded delta is ever thrown away. A keyframe is never gated on the window: at most one is in flight, re-requested when the pipe has drained or after 1 s, and from a 250 ms timer so a still screen also recovers. A newer frame of the same kind replaces an unstarted older one (never a different kind: a JPEG must not delete queued H.264 deltas). Sustained skipping lowers the encoder bitrate 30% per 2 s (floor 600 kbps, recovering 15% per 2 s after 4 s of calm), the encoder has a `DataRateLimits` cap of 1.5x the average per second, and the GOP is 10 s (resync is on demand, TCP does not lose frames). Pages that never send `0x18` keep the old behaviour (a cap on unsent frames). Zoom frames (`0x13`) go through the same queue (and count in the acks).

On the phone: a decoder that falls behind (`decodeQueueSize > 6`), or a frame for a display the page is not showing, discards every delta until a keyframe and asks the Mac for one (re-sending `0x14`), instead of decoding deltas against a missing reference. Streams that fail to start retry with backoff (2, 4, 8, 16, 30 s) and tear down their encoder session; the streams restart when the display arrangement or resolution changes.

Harness bug found and fixed on the way: the emulated link scheduled one `setTimeout` per chunk and could deliver chunks out of order within a millisecond. With 2 KB chunks that corrupted the H.264 stream (decoder error after ~100 frames, shown fps 2-9) and looked like a flow-control throughput collapse. The proxy now uses one FIFO and one timer.

### Galaxy S25, Chrome, real tailnet

Chrome 12x on the S25 (SM-S931B), phone on home Wi-Fi, tailnet direct path (~8 ms RTT), page `bench/web/client.html` served from the Mac with `tailscale serve`, busy screen. Only port 4097 is reachable from the phone on this tailnet, so a temporary path `/glidebench` was added under it (and removed). The screen was kept awake with `svc power stayon true` for the runs and set back to its previous value (0).

| Path | Run | Shown fps | KB/s | Glass-to-glass p50 / p95 ms | Stalls >150 ms | Server CPU |
|---|---|---|---|---|---|---|
| Tuned JPEG | 20 s | 16.6 | 2163 | 74 / 120 | 0 | 10.4% |
| H.264 | 20 s | 55.2 | 675 | 83 / 104 | 0 | 4.2% |
| H.264 | 180 s | 54.0 | 660 | 61 / 71 | 0 | 4.9% |

In the 180 s run the encoder bitrate stayed at 6000 kbps the whole time (no reductions) and 18 keyframes were sent. JPEG is limited by the ~130 KB frame size over Wi-Fi, not by the phone (decode p95 18 ms). Not a lab number: one run each, the phone shared the Wi-Fi with whatever else was on it.

### Bitrate over minutes (ProbeRTT fix)

The 5 s ProbeRTT used to shrink the window to 8 KB, the encoder skipped frames, and every burst of skips cut the bitrate 30%. Now the probe only halves the window for max(250 ms, 3 x RTT), skips during a probe, 1 s after it, or within 0.8 s of a keyframe are not read as congestion, and a cut needs more than 20 skips and over 25% of frames in a 2 s period. Emulated, 120-150 s busy runs: 8 Mbps/40 ms holds 47-52 fps and the bitrate oscillates between 3.9 and 6 Mbps (it was ratcheting down in the first fix attempts); 3 Mbps/80 ms holds 51.6 fps and the bitrate oscillates between 2.0 and 3.6 Mbps around the link rate, never toward the 600 kbps floor. The cost: probes no longer drain the queue as hard, so input pings are slightly worse than the table below (p95 +8 ms at 8 Mbps, +20 ms at 3 Mbps with H.264).

### Input is not regressed

`bench/input-check.mjs` opens a WebSocket like the phone, subscribes to the main display, sends 1250 MOVE messages at 125 Hz (+1 pt for half the run, then back), pings at 20 Hz and counts cursor-feed frames. Old = `origin/main` binary. No clicks were sent (a click would land on the real Mac cursor), so click ordering was not exercised end to end.

Clean loopback (no link emulation, nothing queues, so this only shows the code path did not regress):

| Server | Stream | Cursor feed | Min gap | Ping p50 / p95 / max | Cursor drift after the round trip |
|---|---|---|---|---|---|
| origin/main | JPEG 3.4 fps | 29.0 Hz | 28.3 ms | 0.18 / 0.31 / 0.6 ms | 1 pt |
| this PR (first version) | JPEG 29 fps | 28.9 Hz | 28.4 ms | 0.16 / 0.26 / 0.5 ms | 4 pt |
| this PR (first version) | H.264 ~50 fps | 29.0 Hz | 28.3 ms | 0.19 / 0.31 / 0.4 ms | 2 pt |

Under the emulated weak links on a busy screen (`--busy 1`, 12 s, final build). The cursor feed (0x10) and the pongs share one socket with the media; the ping round trip is the queueing delay, the cursor gap is the arrival spacing. "Link-only" is the same run with no stream.

| Link | Stream | Cursor feed | Cursor gap p50 / p95 / max ms | Ping p50 / p95 / max ms | Ping p95 over link-only |
|---|---|---|---|---|---|
| 3 Mbps, 80 ms | none (link-only) | n/a | n/a | 80.8 / 81.6 / 82.3 | 0 |
| 3 Mbps, 80 ms | H.264 (49 fps) | 29.1 Hz | 33.4 / 42.7 / 74 | 82.5 / 94.6 / 101.5 | +13 |
| 3 Mbps, 80 ms | JPEG (2.3 fps) | 29.2 Hz | 33.0 / 57.2 / 100 | 93.9 / 116.1 / 154.4 | +34 |
| 8 Mbps, 40 ms | none (link-only) | n/a | n/a | 40.8 / 41.7 / 42.4 | 0 |
| 8 Mbps, 40 ms | H.264 (52 fps) | 29.2 Hz | 33.3 / 37.0 / 46 | 40.9 / 47.3 / 50.9 | +6 |
| 8 Mbps, 40 ms | JPEG (4.1 fps) | 29.2 Hz | 32.8 / 49.7 / 62 | 43.4 / 56.2 / 71.3 | +15 |

Before flow control the 3 Mbps H.264 row was ping p50 130 / p95 347 ms (+265). `origin/main` with its JPEG feed on the same busy 3 Mbps link: ping p50 4507 / p95 6497 ms and the cursor feed fell to 14.7 Hz (it queues unboundedly; at 8 Mbps it produced no result). So input now waits behind roughly one bandwidth-delay product of media instead of a queue: the cost is +6 ms at 8 Mbps and +13 ms at 3 Mbps with H.264, not zero. It is not "within a few ms" at 3 Mbps; getting there would need the cursor feed on a second connection or a smaller window (which costs video throughput). Moves and clicks go the other way and are not affected by video.

Motion coalescing and click-flush live in the page (`sendMove`, `flushNow`, lines ~498-545 of `web/index.html`). This PR does not touch them: `git diff origin/main -- web/index.html` has no hunks in that range.

### Mac CPU while streaming

`ps` CPU time of the server over the run, busy screen: baseline JPEG 1.6-1.9%, tuned JPEG 8.2-8.4%, H.264 3.1% (idle screen: 1.8% / 2.5% / near 0%). `powermetrics` needs a password here, so there is no energy figure.

## Not measured

- The installed (home-screen) web app on the S25. The phone has the Glidepad WebAPK (scope `/touchpad/`). I pointed `/touchpad` at the PR build for about two minutes and launched it, but the phone had been picked up (another app was in front) and I could not read the page state, so there is no installed-app number. Restored `/touchpad` to the live server afterwards.
- Single-viewer only: one encoder per display serves all viewers, so one slow phone also lowers quality for the others.
- `vidFail()` turns H.264 off for that page for its lifetime (the user reloads to retry).
- The installed (home-screen) web app on any device.
- Click ordering end to end (see above).
- Earlier note on stalls: loopback and USB runs never exercised TCP head-of-line blocking on their own. Evidence that H.264 plateaus on TCP: none, since it ran at the capture rate (~56 fps), so step 3 (WebRTC/UDP) was not started.
- Mac energy (needs `powermetrics`/sudo); CPU % is the proxy.
- The Samsung phone itself, and the installed home-screen web app (the tablet runs the harness page in a Chrome tab, not the installed app).
