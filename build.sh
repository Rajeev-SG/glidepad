#!/bin/zsh
# Build the Glidepad server into bin/glidepad-server and sign it.
# Signing with a stable certificate keeps the Accessibility / Screen Recording grants across rebuilds
# (ad-hoc signatures change every build, so macOS forgets the grant). Set SIGN_ID to a code-signing
# identity in your keychain; without one the build is ad-hoc signed. Local overrides go in local.env.
set -euo pipefail
cd "${0:A:h}"
[[ -f local.env ]] && source local.env
: ${BUNDLE_ID:=dev.glidepad.server}
: ${BIN:=bin/glidepad-server}
mkdir -p bin
swiftc -O -whole-module-optimization \
  -framework Network -framework CoreGraphics -framework ApplicationServices -framework CryptoKit -framework AppKit \
  -framework IOKit -framework QuartzCore -framework ScreenCaptureKit -framework ImageIO -framework UniformTypeIdentifiers -framework VideoToolbox -framework CoreMedia \
  -o "$BIN" server/main.swift server/agent.swift server/h264.swift
if [[ -n "${SIGN_ID:-}" ]] && security find-identity -p codesigning | grep -q "$SIGN_ID"; then
  codesign -s "$SIGN_ID" -f --identifier "$BUNDLE_ID" "$BIN"
else
  codesign -s - -f --identifier "$BUNDLE_ID" "$BIN"
  echo "Note: ad-hoc signed. Re-grant Accessibility after each rebuild, or set SIGN_ID (see README)."
fi
echo "Built $(pwd)/$BIN"
