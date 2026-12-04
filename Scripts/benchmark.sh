#!/bin/sh
# Frame-time benchmark of the stahl scene.
#
#   Scripts/benchmark.sh [label] [extra StahlHouse flags...]
#
# Renders every real camera (shulman pool interior terrace house aerial grid
# skyline) off-screen at 2560x1440 with the real-time preset, still and with a
# slow dolly plus yaw (--motion case), 60 warm-up frames then 120 measured
# frames each, twice:
#   1. whole-frame timing (one command buffer per frame): the honest GPU frame time
#   2. per-pass timing (one command buffer per pass): where the time goes
# and prints both tables. Results go to bench/<label>/ (TSV, text, last frame
# of every case as PNG). Run it on a quiet machine: other GPU work skews it.
#
# Environment: PRESET (high), WIDTH (2560), HEIGHT (1440), WARMUP (60),
# FRAMES (120), CAMERAS (comma list), PERPASS (1: also run per-pass timing).
set -e
cd "$(dirname "$0")/.."
label=${1:-run}
[ $# -gt 0 ] && shift
out="bench/$label"
mkdir -p "$out"
bin=.build/release/StahlHouse
[ -x "$bin" ] || swift build -c release
common="--bench --preset ${PRESET:-high} --width ${WIDTH:-2560} --height ${HEIGHT:-1440} --warmup ${WARMUP:-60} --frames ${FRAMES:-120}"
[ -n "$CAMERAS" ] && common="$common --cameras $CAMERAS"

echo "== whole frame ($label)"
$bin $common --set passTiming=0 --bench-out "$out/frame.tsv" --bench-images "$out" "$@" | grep -v '^stahl:' | tee "$out/frame.txt"

if [ "${PERPASS:-1}" = 1 ]; then
    echo "== per pass ($label)"
    $bin $common --set passTiming=1 --bench-out "$out/passes.tsv" "$@" | grep -v '^stahl:' | tee "$out/passes.txt"
fi
