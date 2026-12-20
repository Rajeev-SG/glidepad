<p align="center">
  <img src="docs/shots/hero.png" alt="Glidepad: a phone in landscape showing the live Mac screen with a glowing finger trail, and a phone in portrait showing the touchpad with a live minimap" width="100%">
</p>

<h1 align="center">Glidepad</h1>

<p align="center"><b>Turn your phone into a low-latency touchpad, keyboard and live remote screen for your Mac, privately over Tailscale.</b></p>

<p align="center">
  <img alt="Platform: macOS 14+" src="https://img.shields.io/badge/platform-macOS%2014%2B-111?logo=apple&logoColor=white">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white">
  <img alt="Zero dependencies" src="https://img.shields.io/badge/dependencies-zero-30a46c">
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-7aa2ff">
</p>

<p align="center">
  <a href="https://rajeev-sg.github.io/glidepad/"><b>Website</b></a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="#gestures">Gestures</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="#wire-protocol">Protocol</a> ·
  <a href="#troubleshooting">Troubleshooting</a>
</p>

Glidepad is one small Swift binary on your Mac and one HTML file on your phone. There's no app to install, no account, no cloud relay and no third-party code. Open a URL on your tailnet, add it to your home screen, and drive the Mac from the sofa. A live minimap shows every display, so you can see what you're pointing at.

## Features

<table>
  <tr>
    <td width="33%" align="center" valign="top">
      <img src="docs/shots/framed-portrait-glow.png" alt="Portrait touchpad with a glowing finger trail" width="240"><br>
      <b>Touchpad with a glow trail</b><br>
      <sub>Velocity-based acceleration, tap to click, tap-tap-hold to drag, two-finger scroll with inertia. Your finger leaves a trail that shifts colour with speed, and the Mac cursor gets a matching halo.</sub>
    </td>
    <td width="33%" align="center" valign="top">
      <img src="docs/shots/framed-portrait-main.png" alt="Live minimap of the Mac display above the touchpad" width="240"><br>
      <b>Live minimap</b><br>
      <sub>A live thumbnail of the display your cursor is on, with the cursor drawn on the phone. Tap anywhere on it to teleport the cursor there.</sub>
    </td>
    <td width="33%" align="center" valign="top">
      <img src="docs/shots/framed-portrait-switch-display.png" alt="Minimap swiped to a TV display, with an edge arrow pointing back to the cursor" width="240"><br>
      <b>Every screen, one swipe away</b><br>
      <sub>Swipe the minimap to switch displays. If the cursor is on another display, an arrow on the edge points to it. Long-press to drop the cursor in the centre.</sub>
    </td>
  </tr>
  <tr>
    <td align="center" valign="top">
      <img src="docs/shots/framed-portrait-minimap-layout.png" alt="Schematic layout of three displays" width="240"><br>
      <b>Display layout view</b><br>
      <sub>Before thumbnails arrive (or without Screen Recording), the minimap shows your real display arrangement, and tapping still teleports.</sub>
    </td>
    <td align="center" valign="top">
      <img src="docs/shots/framed-portrait-keyboard.png" alt="Keyboard open with a key row of esc, tab, arrows and modifiers" width="240"><br>
      <b>Keyboard and modifier row</b><br>
      <sub>Type straight into the Mac, including emoji and other languages. Esc, Tab, arrows and sticky ⌘ ⌥ ⌃ ⇧ sit above the keyboard, so shortcuts like ⌘C work.</sub>
    </td>
    <td align="center" valign="top">
      <img src="docs/shots/framed-portrait-settings.png" alt="Settings sheet with sensitivity, acceleration and scroll speed sliders" width="240"><br>
      <b>Tune the feel</b><br>
      <sub>Sensitivity, acceleration, scroll speed, natural scrolling, tap to click, haptics, glow effects and more. Settings are saved on the phone.</sub>
    </td>
  </tr>
</table>

<table>
  <tr>
    <td width="50%" align="center" valign="top">
      <img src="docs/shots/framed-landscape-main.png" alt="Landscape two-thumb layout with a live preview of a TV display" width="420"><br>
      <b>Landscape two-thumb mode</b><br>
      <sub>Turn the phone sideways. The pad sits over a large live preview of the Mac screen, with thumb rails for clicks, a scroll strip, media controls and display switching.</sub>
    </td>
    <td width="50%" align="center" valign="top">
      <img src="docs/shots/framed-landscape-point.png" alt="Point mode: touching the preview puts the cursor exactly there" width="420"><br>
      <b>Point mode</b><br>
      <sub>Switch from Trackpad to Point and the pad becomes an absolute map of the display. Put your finger where you want the cursor and it jumps there. Tap to click.</sub>
    </td>
  </tr>
  <tr>
    <td align="center" valign="top">
      <img src="docs/shots/framed-landscape-typing-zoom.png" alt="Typing zoom view: a magnified strip around the Mac caret above the keyboard" width="420"><br>
      <b>Typing zoom view</b><br>
      <sub>Typing in landscape replaces the pad with a magnified, live strip around the Mac cursor, so you can see what you're typing from across the room.</sub>
    </td>
    <td align="center" valign="top">
      <img src="docs/shots/framed-landscape-lefty.png" alt="Left-handed landscape layout with the rails swapped" width="420"><br>
      <b>Play/seek bar and left-handed rails</b><br>
      <sub>⏪ ⏯ ⏩ send ← / Space / →, which seek and pause in most players. The Mac reports what's playing (for example <i>Video · AirPlay</i>). A left-handed option swaps the rails.</sub>
    </td>
  </tr>
</table>

<p align="center">
  <img src="docs/shots/glide.webp" alt="Animated: a finger draws a figure eight and the Mac cursor follows on the live minimap, then a tap ripples" width="260"><br>
  <sub>Real app, mock server, synthetic desktop. All screenshots are made this way; no real screen content is shown.</sub>
</p>

**Also:** it works only over your own tailnet; the screen stays awake while you use it (wake lock, needs HTTPS); it reconnects on its own after sleep or a network change; and haptic ticks work on Android.

## Quick start

**You need**

- macOS 14 Sonoma or later
- Xcode Command Line Tools with Swift 6 (`xcode-select --install`)
- [Tailscale](https://tailscale.com/download) on the Mac and on the phone, signed in to the same tailnet

**Install**

```sh
git clone https://github.com/Rajeev-SG/glidepad.git
cd glidepad
./install.sh
```

`install.sh` builds `bin/glidepad-server` and installs it as a login agent (`~/Library/LaunchAgents/dev.glidepad.plist`, starts at login and restarts if it stops). It then publishes the server on your tailnet with `tailscale serve` and prints a URL like:

```
Open on your phone: https://your-mac.your-tailnet.ts.net/glidepad/
```

**Grant permissions.** The first run asks for two permissions. Add `bin/glidepad-server` in **System Settings → Privacy & Security**:

| Permission | Needed for |
|---|---|
| **Accessibility** | Moving the cursor, clicking, scrolling and typing (CGEvent injection) |
| **Screen & System Audio Recording** | Minimap thumbnails, landscape preview and the typing zoom view (optional) |

Restart the agent after granting them: `launchctl kickstart -k gui/$(id -u)/dev.glidepad`.

**On the phone:** open the printed URL, then use **Share → Add to Home Screen** (iOS) or **Install app** (Android) to run it full screen with no browser bars.

### Keep permissions across rebuilds (stable signing)

macOS ties Accessibility and Screen Recording grants to the binary's code signature. An ad-hoc signature changes every build, so macOS forgets the grant. To fix this, sign with a certificate of your own:

1. Open **Keychain Access → Certificate Assistant → Create a Certificate…**
2. Name it (for example `Glidepad Dev`), set **Identity Type: Self Signed Root** and **Certificate Type: Code Signing**, then click Create.
3. Build with it:

   ```sh
   SIGN_ID="Glidepad Dev" ./install.sh
   ```

   Or put it in `local.env` (gitignored) so every build uses it:

   ```sh
   SIGN_ID="Glidepad Dev"
   ```

Grant the permissions once more after the first signed build. Later rebuilds keep them. `build.sh` finds `Glidepad Dev` by itself and stops with an error rather than build without it.

### Configuration (`local.env` or environment)

| Variable | Default | Meaning |
|---|---|---|
| `SIGN_ID` | `Glidepad Dev` if present | Code-signing identity used by `build.sh`. With none, the build stops |
| `ALLOW_ADHOC` | (unset) | `1` allows an ad-hoc build that loses permissions (CI only) |
| `BUNDLE_ID` | `dev.glidepad.server` | Signing identifier |
| `LABEL` | `dev.glidepad` | LaunchAgent label |
| `BIN` | `bin/glidepad-server` | Output binary |
| `PORT` | `8787` | Local HTTP/WebSocket port |
| `TS_HTTPS_PORT` | `443` | HTTPS port used by `tailscale serve` |
| `SKIP_SERVE` | (unset) | Set to skip the `tailscale serve` step |

Logs go to `/tmp/glidepad.log`.

### Uninstall

```sh
launchctl bootout gui/$(id -u)/dev.glidepad
rm ~/Library/LaunchAgents/dev.glidepad.plist
tailscale serve --https=443 --set-path=/glidepad off
```

Then remove `glidepad-server` from the Accessibility and Screen Recording lists.

## Security

- **Tailnet only.** The server listens on all interfaces but immediately drops any connection that isn't from loopback (`127.0.0.0/8`, `::1`) or Tailscale's ranges (`100.64.0.0/10` CGNAT and `fd7a:115c:a1e0::/48`, including IPv4-mapped forms).
- **No drive-by control from web pages.** The WebSocket only accepts a browser connection whose `Origin` matches the server's own host, so a website open on your Mac (or a phone) can't connect to `127.0.0.1` and inject input. Requests whose `Host` isn't loopback, a Tailscale IP or a `*.ts.net` name get `403`, which blocks DNS-rebinding. Add other names with `ALLOWED_HOSTS=name1,name2` in `local.env`.
- **No authentication of its own.** Anyone who can reach it can move your mouse and type on your Mac. Your tailnet is the boundary: use Tailscale ACLs if you share your tailnet with other people.
- **Never expose it publicly.** Don't use `tailscale funnel`, port forwarding or a reverse proxy to the internet. `tailscale serve`, which `install.sh` uses, is visible to your tailnet only.
- The static file server serves only the `web/` folder (no `..`, no symlink escapes), and WebSocket messages are capped at 1 MiB.

## Gestures

### Pad

| Gesture | Action |
|---|---|
| 1 finger move | Move the cursor (velocity-based acceleration) |
| Tap | Left click |
| Tap, tap | Double click (a third tap makes a triple click) |
| Tap, then tap-and-hold and move | Drag (left button held until you lift) |
| 2 fingers move | Scroll, with inertia when you flick |
| 2-finger tap | Right click |
| 3 fingers swipe ← / → | Switch Spaces (⌃→ / ⌃←) |
| 3 fingers swipe ↑ | Mission Control (⌃↑) |
| Hold **Left** / **Right** + move with another finger | Drag or select with that button |

### Minimap (portrait)

| Gesture | Action |
|---|---|
| Tap | Teleport the cursor to that spot |
| Long-press | Teleport to the centre of the display |
| Swipe left / right | Show the next / previous display |
| Tap a dot | Jump to that display |
| Chevron / pill | Collapse to a small pill / expand again |

### Landscape

| Control | Action |
|---|---|
| Left rail | **Scroll** strip (drag up/down, flick for inertia) and a tall **Left click** button (hold to drag) |
| Right rail | Settings, keyboard, next display, ⏪ ⏯ ⏩, and a tall **Right click** button |
| Display name pill | Next display |
| **Trackpad / Point** | Relative touchpad, or absolute: touch = cursor goes exactly there, tap = click |
| Keyboard open | The pad becomes the typing zoom view |
| Left-handed setting | Swaps the two rails |

In landscape the app asks for full screen on your first touch, where the browser allows it.

### Keyboard

Type normally, and text is sent as Unicode, so emoji, accents and IME composition work. Backspace, ⌥⌫ (word), ⌘⌫ (line), forward delete and Return map to the matching keys. The row above the keyboard has **esc**, **tab**, **← ↓ ↑ →** and sticky **⌘ ⌥ ⌃ ⇧**. Tap a modifier, then a key (for example ⌘ then `c`). **⌄** hides the keyboard. A hardware keyboard paired with the phone works too: text is typed as usual, and arrows, Enter, Esc and Tab pass through with their modifiers.

### Media bar

| Button | Sends | Effect |
|---|---|---|
| ⏪ | ← | Seek back in most web and desktop players |
| ⏯ | Space | Play / pause the focused player |
| ⏩ | → | Seek forward |

The label above the bar shows what the Mac reports as playing, such as an app name or `→ AirPlay`. Turn off **Always show play/seek bar** to show it only while something is playing.

## Settings

| Setting | Default | What it does |
|---|---|---|
| Sensitivity | 1.50× (0.4–4) | Base pointer gain per CSS pixel of finger travel |
| Acceleration | 1.10 (0–3) | Extra gain as finger speed rises (capped at 2.5 px/ms) |
| Scroll speed | 1.80× (0.3–5) | Two-finger and scroll-strip speed |
| Natural scrolling | On | Content follows your fingers |
| Tap to click | On | Taps click; off means use the buttons |
| Haptics | On | Short vibration on clicks (Android; iOS browsers don't expose vibration) |
| Always show play/seek bar | On | Otherwise it appears only while media plays |
| Glow effects | On | Finger trail and ripples (off by default if the phone asks for reduced motion) |
| Show minimap | On | Live minimap in portrait |
| Left-handed (landscape) | Off | Swaps the landscape rails |

The settings sheet also shows the connection state and the WebSocket URL. Settings are stored in the phone's `localStorage`.

## How it works

```
 Phone (one HTML file)                         Mac (one Swift binary)
 ┌──────────────────────────┐   HTTPS / WSS   ┌──────────────────────────────────────────┐
 │ touch → gestures → bytes │ ──────────────▶ │ tailscale serve ─▶ 127.0.0.1:8787        │
 │ glow trail (canvas)      │   tailnet only  │ Network.framework HTTP + WebSocket       │
 │ minimap / preview / zoom │ ◀────────────── │ CGEvent: mouse, scroll, keys, text       │
 └──────────────────────────┘  binary frames  │ ScreenCaptureKit: JPEG thumbnails + zoom │
                                              │ IOKit power assertions: "now playing"    │
                                              │ NSPanel halo around the cursor           │
                                              └──────────────────────────────────────────┘
```

- **Single Swift binary, zero dependencies.** `server/main.swift` uses only Apple frameworks: `Network.framework` (`NWListener` with `TCP_NODELAY`) serves the static files and a hand-written RFC 6455 WebSocket. All input runs on one serial, user-interactive queue and is injected with `CGEvent` at the HID tap. It's built with plain `swiftc -O`.
- **Single-file web app.** `web/index.html` holds the whole client, with no framework or build step. Messages use preallocated binary buffers. When the socket backs up, motion is coalesced, and a click or key press flushes pending motion first so events stay in order.
- **Live screens, cheaply.** ScreenCaptureKit captures only the display a phone is watching. Phones with WebCodecs get hardware H.264 (VideoToolbox, 1440 px wide, up to 60 fps, only when the picture changes); everything else gets 1280 px JPEGs at about 30 fps, polling slower while the screen is still. Add `?jpeg=1` to the page URL to force JPEG. The Mac cursor isn't baked in: the server streams cursor position at up to 30 Hz, and the phone draws its own dot so it never lags the image. The typing zoom view captures a strip about 150 pt tall around the cursor at up to ~15 fps (JPEG), shaped to fit the phone.
- **Feedback on both ends.** The phone draws the glow trail on a canvas whose animation loop stops when idle. The Mac shows a soft halo behind the cursor while the phone drives it: cyan when moving, amber while a button is held, teal when scrolling, with ripples on clicks. The halo fades 0.9 s after you stop.
- **Measured latency.** WebSocket round-trip (phone ping → server echo):

  | Path | Round-trip |
  |---|---|
  | Local loopback | ~0.06 ms |
  | Through the Tailscale HTTPS proxy (`tailscale serve`) | ~0.2 ms |
  | Phone → Mac over the tailnet (Wi-Fi) | single-digit ms |

  The status pill in the corner shows the live round-trip.

## Voice agent (opt-in, experimental)

Hold the mic on the phone page, say what you want ("open Safari and search for weather in London"), and an agent does it on the Mac one step at a time while you watch the live minimap. It is **off by default** and toggleable per phone: once OpenGCUA is fetched on the Mac, a **Voice agent (computer use)** switch appears in the phone's settings. Nothing runs and the mic never appears until you turn it on; turning it off stops any running task and brings back the normal touchpad layout.

```sh
./agent/fetch-opengcua.sh          # OpenGCUA (Tongyi-MAI, Apache-2.0), pinned
export OPENROUTER_API_KEY=...      # or keep it in ~/.config/claude-openrouter/env.sh
```

- **How it works.** The server spawns `agent/glidepad_agent.py` on the first request (via `uv run`, standard library only) and stops it after 5 idle minutes. The sidecar runs OpenGCUA's `MaiUICodeAgent` with `qwen/qwen3.8-27b` on OpenRouter (the only model it will call). The model writes pyautogui code, but that code runs against a shim, not the Mac: each call becomes a JSON action the server performs with the same injector the touchpad uses. Screenshots come from the server (ScreenCaptureKit, at point size, so model coordinates are plain fractions of the display).
- **Which screen.** The display the minimap is showing when you speak. Open `/?agentDisplay=<id>` to pin one; the minimap then follows the display the agent is working on.
- **Layout.** The touchpad never goes away. In portrait the agent is a bottom sheet above the normal button bar: drag its header (or flick) between Peek (one status line), Half and Tall (stops below the minimap), or tap the header to toggle Peek/Half; the last size you pick is remembered. The mic is a round hold-to-talk button on the sheet's top edge (tap it to resume when paused); the pencil and Stop sit in the header. Everything above the sheet is pad, with the hint and the play/seek pill moved up to sit above it. The sheet rises to Half when a task starts, grows to show the whole yes/no card, and settles back about 4 s after the task ends, but stops resizing itself once you have moved it during a task. Typing adds a field + Send row to the sheet above the soft keyboard and restores the size when closed. In landscape the mic and Stop are at the top of the right rail (they swap sides with Left-handed), and a translucent status pill at the foot of the pad expands into a resizable log overlay (drag it down to fold it away) that also shows the yes/no card. Checked at 360, 390 and 844x390.
- **Interrupt.** Speak again and the current step is cancelled; what you said becomes the next instruction, with the earlier one as context.
- **Take over.** Any touch on the pad (move, tap, scroll) takes the pointer and pauses the agent at once. Say "carry on" or tap the mic to resume. "Stop" cancels.
- **Yes-gate.** Fails closed, and does not trust what the model says about its own step. Obvious wording (send, submit, pay, buy, delete, post, `CONFIRM:`) is held outright. Any other step that clicks, drags, presses Return or a shortcut is first shown, with a fresh screenshot, to a separate model call that answers "could this send, submit, post, pay or delete something irreversible?"; an error or unclear answer counts as yes. A held step waits for a spoken or tapped yes. Anything other than a clear yes, or 90 seconds of silence, is a no.
- **Done means checked.** When the model says it finished, the agent takes a fresh screenshot and asks whether the screen clearly shows the request done. If not, the card says "Not sure it worked" with the reason instead of "Done".
- **Ghost marker.** A green dashed ring shows on the minimap where the agent is about to click.
- **Spend.** Tracked in `~/.glidepad/agent-spend.json`; the sidecar refuses new model calls past `GLIDEPAD_AGENT_BUDGET_USD` (default 4).
- **Limits.** The model's code runs through an allow-list (no `os`, `subprocess`, `open`, dunder access), which is a guard rail and not a sandbox. The yes-gate is a second model's judgement plus keywords, so it can still be wrong; treat it as a safety net, not a guarantee. Voice uses the phone browser's own speech recognition, so it needs HTTPS (Tailscale serve) or `localhost`, and it will transcribe anyone in the room. The agent sees one display at a time and can lose its way on a cluttered desktop.

<p align="center"><img src="docs/shots/voice-agent-layout-options.png" width="720" alt="Agent panel layout: status and step log on top, one control row with type, hold-to-talk and stop"></p>

## Wire protocol

All messages are binary WebSocket frames. The first byte is the type, and numbers are little-endian (`f32` = float32, `u16`/`u32` = unsigned).

**Phone → Mac**

| Type | Name | Payload | Notes |
|---|---|---|---|
| `0x01` | MOVE | `f32 dx, f32 dy` | Relative motion in points, after gain |
| `0x02` | DOWN | `u8 button` | 0 left, 1 right, 2 middle |
| `0x03` | UP | `u8 button` | |
| `0x04` | CLICK | `u8 button, u8 count` | count 1–3 (double/triple click) |
| `0x05` | SCROLL | `f32 dx, f32 dy` | Pixel scroll, accumulated on the Mac |
| `0x06` | SCROLL_END | (none) | Resets the scroll accumulator (server only, unused by the web app) |
| `0x07` | TEXT | UTF-8 bytes | Typed as Unicode, newline = Return |
| `0x08` | KEY | `u16 keycode, u8 mods` | macOS virtual keycode; mods: 1 ⌘, 2 ⇧, 4 ⌥, 8 ⌃ |
| `0x09` | PING | `u32 id` | Echoed back unchanged |
| `0x0B` | MEDIA | `u8 action` | 0 play/pause, 1 next, 2 previous as HID media keys (server only, unused by the web app) |
| `0x0D` | TELEPORT | `u32 display, f32 fx, f32 fy` | Warp to a fraction (0–1) of a display |
| `0x11` | SUBSCRIBE | `u32 display` | Stream thumbnails and cursor for this display (0 = stop) |
| `0x15` | MEDIA_ACK | `u32 LE` | Total media bytes (`0x0F`, `0x14`, `0x17`) received since the socket opened, sent by the page every 8 ms when it changed. The Mac keeps in-flight media under a window sized from the acked rate and RTT, so a slow link drops frames and lowers the video bitrate instead of queueing seconds of them, and cursor frames and pongs never wait behind more than one window |
| `0x17` | MEDIA_CHUNK | `u8 last, bytes` | One media message cut into 2 KB pieces; the page joins them until `last = 1` and then handles the result as the original `0x0F`/`0x14` message |
| `0x18` | FLOW | none | Client to Mac: this page acks media bytes and reassembles `0x17`; turns flow control on. Pages that never send it keep the old unchunked behaviour |
| `0x14` | VIDEO | `u8 on` | 1 = this phone can decode H.264 (WebCodecs): the minimap arrives as `0x14` video instead of `0x0F` JPEGs. 0 = back to JPEG |
| `0x12` | ZOOM | `u8 on, f32 aspect` | Typing zoom view on/off and its width/height ratio |

**Mac → Phone**

| Type | Name | Payload | Notes |
|---|---|---|---|
| `0x09` | PONG | `u32 id` | Reply to PING |
| `0x0C` | MEDIA_STATE | `u8 active, UTF-8 label` | Sent on connect and when it changes (checked every 1.5 s) |
| `0x0E` | DISPLAYS | UTF-8 JSON | `{"displays":[{id,name,x,y,w,h,main}],"cursorDisplay":id}` in global points |
| `0x0F` | FRAME | `u32 display, JPEG` | Thumbnail of a subscribed display |
| `0x10` | CURSOR | `f32 x, f32 y, u32 display` | Global cursor position, up to 30 Hz while subscribed |
| `0x14` | VIDEO | `u32 display, u8 key, Annex B H.264` | Baseline, no B-frames, SPS/PPS before each keyframe (SPS carries `max_num_reorder_frames = 0` so decoders don't buffer). Keyframe on subscribe, every 2 s and after the socket backs up |
| `0x13` | ZOOMFRAME | `f32 x, f32 y, f32 w, f32 h, JPEG` | Zoom strip and the rectangle it covers |

Agent mode adds JSON **text** frames in both directions (binary frames are unchanged). Phone to server: `{"a":"say","text","d"}`, `{"a":"answer","yes"}`, `pause`, `resume`, `stop`. Server to phone: `hello`, `state`, `target`, `heard`, `ghost`, `step`, `gate`, `done` (with `verified`, `note`), `error`. Text frames are ignored unless agent mode is on.

The phone pings every 2 s and reconnects with backoff (60 ms → 5 s) if the socket closes or goes quiet for 6.5 s.

## Troubleshooting

<details>
<summary><b>Accessibility shows Glidepad as enabled, but the cursor doesn't move</b></summary>

The binary was rebuilt with a new signature, so the old grant no longer matches. In **System Settings → Privacy & Security → Accessibility**, select the entry, remove it with **−**, add `bin/glidepad-server` again with **+**, then restart the agent with `launchctl kickstart -k gui/$(id -u)/dev.glidepad`. To stop this happening, set up [stable signing](#keep-permissions-across-rebuilds-stable-signing).
</details>

<details>
<summary><b>The minimap says "Grant Screen Recording on the Mac for live preview"</b></summary>

Add `bin/glidepad-server` under **Privacy & Security → Screen & System Audio Recording**, then restart the agent. Until then, the minimap shows the display layout and teleport still works. The log shows `Screen capture unavailable (grant Screen Recording)`.
</details>

<details>
<summary><b>The status dot stays red or amber</b></summary>

- Check that the phone is connected in the Tailscale app and that the Mac is online: `tailscale status`.
- Check the proxy: `tailscale serve status` should show the `/glidepad` path proxying to `http://127.0.0.1:8787`.
- Check the server: `tail -f /tmp/glidepad.log`. A line like `Rejected connection from …` means the connection came from outside loopback or Tailscale.
- Use the exact URL that `install.sh` printed, including the trailing `/glidepad/`.
</details>

<details>
<summary><b>The screen dims while I'm using it</b></summary>

The wake lock needs HTTPS. Use the `https://…ts.net/glidepad/` URL, not `http://100.x.y.z:8787`. The settings sheet says `wake lock needs HTTPS` when it isn't available.
</details>

<details>
<summary><b>The landscape view has browser bars</b></summary>

Add the page to your home screen. It then opens full screen. In a normal Android browser tab, the first touch in landscape asks for full screen.
</details>

<details>
<summary><b>The cursor is too fast or too slow</b></summary>

Open settings (gear icon) and adjust **Sensitivity** for overall speed and **Acceleration** for how much faster quick flicks go. Gain is based on how far your finger moves on screen, so rotating the phone doesn't change the feel.
</details>

<details>
<summary><b>Port 8787 is already in use</b></summary>

Set `PORT=…` in `local.env` and run `./install.sh` again. It rewrites the LaunchAgent and the `tailscale serve` mapping.
</details>

## Project layout

```
server/main.swift   the Mac server (input, HTTP/WebSocket, capture, halo)
server/agent.swift  opt-in voice-agent host (spawns the sidecar, performs its actions)
agent/              the sidecar (Python, stdlib only) and its tests
review.sh           build + sidecar tests + display-switch test (bench/display-switch.sh) + page script parse
web/index.html      the whole phone app
web/manifest.webmanifest, web/icon.svg
build.sh            swiftc + codesign
install.sh          build, LaunchAgent, tailscale serve
docs/               GitHub Pages site and screenshots
```

## License

[MIT](LICENSE) © 2026 Rajeev Gill


## Live-screen benchmark

`bench/bench.mjs` measures the live screen end to end: frames delivered, bytes, decode time, glass-to-glass latency (a ms counter in a Mac window, read back out of every decoded frame) and server CPU. Results and the attempt log are in [docs/live-screen-benchmark.md](docs/live-screen-benchmark.md). `bench/page-check.mjs` loads the real page and reports which path it used.

```sh
./build.sh
node bench/bench.mjs --secs 15 --codec h264            # headless Chrome on the Mac as the client
node bench/bench.mjs --android <adb-serial> --codec h264  # Chrome on a real Android device over adb
```
