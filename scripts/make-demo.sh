#!/bin/zsh
# Turns a screen recording into the README demo: docs/demo.gif (small, looping, sharp text).
# Usage: ./scripts/make-demo.sh recording.mov [start-seconds] [duration-seconds] [speed]
#   e.g. ./scripts/make-demo.sh ~/Desktop/demo.mov 2 18 1.25
# Requires ffmpeg; gifsicle (optional) shrinks the result further: brew install ffmpeg gifsicle
set -euo pipefail
cd "$(dirname "$0")/.."

INPUT=${1:?usage: make-demo.sh recording.mov [start] [duration] [speed]}
START=${2:-0}
DURATION=${3:-20}
SPEED=${4:-1}
WIDTH=${WIDTH:-880}     # crisp in the README column without a huge file
FPS=${FPS:-12}
OUT=docs/demo.gif

mkdir -p docs
PALETTE=$(mktemp -t framecap-palette).png
trap 'rm -f "$PALETTE"' EXIT

FILTERS="setpts=PTS/$SPEED,fps=$FPS,scale=$WIDTH:-2:flags=lanczos"

# Two passes: build an optimal 256-colour palette for this clip, then encode with it.
ffmpeg -loglevel error -y -ss "$START" -t "$DURATION" -i "$INPUT" \
  -vf "$FILTERS,palettegen=max_colors=256:stats_mode=diff" "$PALETTE"
ffmpeg -loglevel error -y -ss "$START" -t "$DURATION" -i "$INPUT" -i "$PALETTE" \
  -lavfi "$FILTERS [x]; [x][1:v] paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle" \
  -loop 0 "$OUT"

# Lossy re-compression: usually halves the size with no visible difference on screen content.
if command -v gifsicle >/dev/null; then
  gifsicle -O3 --lossy=${LOSSY:-40} --batch "$OUT"
fi

echo "Wrote $OUT ($(du -h "$OUT" | cut -f1))"
