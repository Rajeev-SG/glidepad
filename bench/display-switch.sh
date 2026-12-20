#!/bin/zsh
# Display-switch regression: synthetic H.264 streams from the real encoder path (bench/synth-h264.swift + server/h264.swift) are
# replayed to the real web/index.html in headless Chrome, which switches between every pair of displays in H.264 and in JPEG mode.
# Touches no screen capture, no input, no permissions, so it is safe to run on any Mac. Skipped when Chrome is missing.
set -euo pipefail
cd "${0:A:h}/.."
CHROME="/Applications/Google Chrome.app"
[[ -d "$CHROME" ]] || { echo "display-switch: Google Chrome not found, skipping"; exit 0; }
command -v node >/dev/null || { echo "display-switch: node not found, skipping"; exit 0; }
T=$(mktemp -d); trap 'trash "$T" 2>/dev/null || true' EXIT
mkdir -p "$T/src"; cp bench/synth-h264.swift "$T/src/main.swift"      # top-level code must live in main.swift
swiftc -O -framework ScreenCaptureKit -framework VideoToolbox -framework CoreMedia -framework CoreVideo -framework QuartzCore \
  -o "$T/synth" "$T/src/main.swift" server/h264.swift
"$T/synth" "$T/streams.json"
node bench/display-switch-check.mjs --streams "$T/streams.json"
node bench/display-switch-check.mjs --streams "$T/streams.json" --jpeg 1
