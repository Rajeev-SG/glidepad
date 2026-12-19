#!/bin/zsh
# Build, install as a login agent (always on, restarts if it dies) and publish on your tailnet.
set -e
cd "${0:A:h}"
[[ -f local.env ]] && source local.env
: ${LABEL:=dev.glidepad}
: ${BIN:=bin/glidepad-server}
: ${PORT:=8787}
: ${TS_HTTPS_PORT:=443}
export BIN
./build.sh
PLIST=~/Library/LaunchAgents/$LABEL.plist
cat > $PLIST <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$PWD/$BIN</string></array>
  <key>EnvironmentVariables</key><dict><key>WEB_DIR</key><string>$PWD/web</string><key>PORT</key><string>$PORT</string></dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardOutPath</key><string>/tmp/glidepad.log</string>
  <key>StandardErrorPath</key><string>/tmp/glidepad.log</string>
</dict></plist>
P
launchctl bootout gui/$(id -u)/$LABEL 2>/dev/null || true
launchctl bootstrap gui/$(id -u) $PLIST
if command -v tailscale >/dev/null && [[ -z "${SKIP_SERVE:-}" ]]; then
  tailscale serve --bg --https=$TS_HTTPS_PORT --set-path=/glidepad http://127.0.0.1:$PORT >/dev/null
  HOST=$(tailscale status --json | python3 -c 'import json,sys;print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))')
  SUFFIX=$([[ $TS_HTTPS_PORT == 443 ]] && echo "" || echo ":$TS_HTTPS_PORT")
  echo "Open on your phone: https://$HOST$SUFFIX/glidepad/"
else
  echo "Server running on port $PORT. Expose it with: tailscale serve --bg --set-path=/glidepad http://127.0.0.1:$PORT"
fi
