#!/bin/zsh
# render-guggenheim-gallery.sh — render the Guggenheim gallery into docs/gallery/guggenheim/.
#
# 2560x1440, 8-bit PNG, film tier, plus one real-time still (the `high` preset).
# Takes about 8 minutes on an M2.
#
# Usage: scripts/render-guggenheim-gallery.sh [output-dir] [frames]
set -euo pipefail

root=${0:A:h:h}
out=${1:-$root/docs/gallery/guggenheim}
frames=${2:-64}
mkdir -p "$out"

cd "$root"
swift build -c release --product Guggenheim
bin="$root/.build/release/Guggenheim"

render() {   # render <file> <camera> [flags...]
    local file=$1 camera=$2; shift 2
    echo "== $file"
    "$bin" --headless --camera "$camera" --width 2560 --height 1440 \
        --frames "$frames" --out "$out/$file" "$@" | grep -E "^Wrote" || true
}

for camera in rotunda spiral up ramp across bay top monument barrier; do
    render "$camera.png" "$camera" --preset film
done
render realtime-high-rotunda.png rotunda --preset high
