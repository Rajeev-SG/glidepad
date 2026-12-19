#!/bin/zsh
# Busy-screen matrix: baseline JPEG settings / tuned JPEG / H.264, each on a clean link and two emulated weak links.
# Usage: bench/matrix.sh > results.jsonl   (headless Chrome client on the Mac)
cd "${0:A:h}/.."
B="THUMB_MS=150,THUMB_EVERY=2,THUMB_W=1440,THUMB_Q=0.72"
for link in none 8000:40 3000:80; do
  for kind in baseline jpeg h264; do
    args=(--secs 15 --busy 1 --label "$kind/$link")
    [[ $link != none ]] && args+=(--link $link)
    if [[ $kind == baseline ]]; then args+=(--codec jpeg --env $B); else args+=(--codec $kind); fi
    node bench/bench.mjs $args 2>/dev/null | tail -1
  done
done
