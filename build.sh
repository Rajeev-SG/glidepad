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
# No SIGN_ID: use the "Glidepad Dev" identity if the keychain has one.
if [[ -z "${SIGN_ID:-}" ]] && security find-identity -p codesigning | grep -q '"Glidepad Dev"'; then SIGN_ID="Glidepad Dev"; fi
if [[ -n "${SIGN_ID:-}" ]]; then
  if ! security find-identity -p codesigning | grep -q "$SIGN_ID"; then
    echo "Error: signing identity '$SIGN_ID' is not in the keychain." >&2; exit 1
  fi
  codesign -s "$SIGN_ID" -f --identifier "$BUNDLE_ID" "$BIN"
elif [[ "${ALLOW_ADHOC:-}" == 1 ]]; then
  codesign -s - -f --identifier "$BUNDLE_ID" "$BIN"   # CI only: the grant does not matter there
else
  echo "Error: no stable signing identity, so macOS would drop the Screen Recording and Accessibility grants." >&2
  echo "Create a 'Glidepad Dev' code-signing certificate (see README) or set ALLOW_ADHOC=1 for a throwaway build." >&2
  exit 1
fi
echo "Built $(pwd)/$BIN"
