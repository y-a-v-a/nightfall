#!/bin/zsh
# render-gallery.sh — render the Nightfall gallery into docs/gallery/.
#
# Every camera at 2560x1440 in the film tier, plus shulman and terrace on the
# hazy night, plus shulman in the sodium and 1960 lighting eras. 8-bit PNG.
# Takes about 15 minutes on an M-series Mac (film tier, 64 frames a still).
#
# Usage: Scripts/render-gallery.sh [output-dir] [frames]
set -euo pipefail

root=${0:A:h:h}
out=${1:-$root/docs/gallery}
frames=${2:-64}
mkdir -p "$out"

cd "$root"
swift build -c release
bin="$root/.build/release/StahlHouse"

render() {   # render <file> <camera> [env assignments...]
    local file=$1 camera=$2; shift 2
    echo "== $file"
    env "$@" "$bin" --headless --camera "$camera" --preset film \
        --width 2560 --height 1440 --frames "$frames" --out "$out/$file" \
        | grep -E "^Wrote" || true
}

for camera in shulman terrace pool interior house aerial grid skyline overview; do
    render "$camera.png" "$camera" STAHL_NIGHT=clear STAHL_ERA=led
done
render shulman-hazy.png shulman STAHL_NIGHT=hazy STAHL_ERA=led
render terrace-hazy.png terrace STAHL_NIGHT=hazy STAHL_ERA=led
render shulman-sodium.png shulman STAHL_NIGHT=clear STAHL_ERA=sodium
render shulman-1960.png shulman STAHL_NIGHT=clear STAHL_ERA=1960
