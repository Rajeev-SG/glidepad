#!/bin/zsh
# The repo's one review command: build the server, then check the agent sidecar.
set -euo pipefail
cd "${0:A:h}"
./build.sh
uv run python -m unittest agent/test_agent.py
./bench/display-switch.sh
node -e "const s=require('fs').readFileSync('web/index.html','utf8');const m=[...s.matchAll(/<script>([\s\S]*?)<\/script>/g)].map(x=>x[1]);m.forEach(c=>new Function(c));console.log('web scripts parse')"
