#!/bin/zsh
# Fetch OpenGCUA (Tongyi-MAI, Apache-2.0), the agent the sidecar drives. Pinned so a rebuild is repeatable.
set -euo pipefail
DEST="${OPENGCUA_DIR:-$HOME/.glidepad/OpenGCUA}"
PIN=55c33ae
if [[ ! -d "$DEST/.git" ]]; then
  mkdir -p "${DEST:h}"
  git clone --quiet https://github.com/Tongyi-MAI/OpenGCUA.git "$DEST"
fi
git -C "$DEST" fetch --quiet origin
git -C "$DEST" checkout --quiet "$PIN"
echo "OpenGCUA at $PIN in $DEST"
