#!/bin/zsh
# render-tranquility-gallery.sh — render the Tranquility Base gallery into docs/gallery/tranquility/.
#
# 2560x1440, 8-bit PNG, film tier:
#   - the site in the morning light of the moonwalk (sun 14 degrees up in the east);
#   - four views at night: earthlight, stars and the visitors' work lights (TRANQ_TIME=night);
#   - one real-time still (the `high` preset).
# Takes about 15 minutes on an M2.
#
# Usage: scripts/render-tranquility-gallery.sh [output-dir] [frames]
set -euo pipefail

root=${0:A:h:h}
out=${1:-$root/docs/gallery/tranquility}
frames=${2:-64}
mkdir -p "$out"

cd "$root"
swift build -c release
bin="$root/.build/release/Tranquility"

render() {   # render <file> <camera> [flags...] [-- env assignments...]
    local file=$1 camera=$2; shift 2
    local flags=() envs=()
    while (( $# )) && [[ $1 != -- ]]; do flags+=("$1"); shift; done
    (( $# )) && shift
    envs=("$@")
    echo "== $file"
    env "${envs[@]}" "$bin" --headless --camera "$camera" --width 2560 --height 1440 \
        --frames "$frames" --out "$out/$file" "${flags[@]}" | grep -E "^Wrote" || true
}

film=(--preset film)

for camera in hero overview earth earthrise lander.hero lander.ladder lander.plaque lander.pad \
              easep lrrr flag flag.close tv jettison jettison.sun overshoes tools.close visitor-companion visitor-visor visitor-shadow \
              ground.bootprint ground.upsun ground.littlewest ground.lroc; do
    render "$camera.png" "$camera" "${film[@]}"
done
for camera in hero visitor-night overview easep; do
    render "night-$camera.png" "$camera" "${film[@]}" -- TRANQ_TIME=night
done
render realtime-high-hero.png hero --preset high
