#!/bin/zsh
# render-gallery.sh — render the Nightfall gallery into docs/gallery/.
#
# 2560x1440, 8-bit PNG, film tier unless noted:
#   - every camera of the stahl scene on the clear night (LED street lights);
#   - the hazy night (no moon, a low cloud deck lit by the city) from two views;
#   - shulman in the sodium and 1960 lighting eras;
#   - the dusk scene (--scene stahl-dusk) from the terrace;
#   - one real-time still: the `high` preset at the render scale that dynamic
#     resolution settles at on that camera (REALTIME_SCALE, see docs/PERFORMANCE.md);
#   - two debug views (--view).
# The set is kept to about 80 MB, because the repository is public.
# Takes about 25 minutes on an M2 (film tier, 64 frames a still).
#
# Usage: Scripts/render-gallery.sh [output-dir] [frames]
set -euo pipefail

root=${0:A:h:h}
out=${1:-$root/docs/gallery}
frames=${2:-64}
# Shulman settles at 0.44 standing still in the 600-frame benchmark (docs/PERFORMANCE.md).
realtime_scale=${REALTIME_SCALE:-0.44}
mkdir -p "$out"

cd "$root"
swift build -c release
bin="$root/.build/release/StahlHouse"

render() {   # render <file> <camera> [StahlHouse flags...] [-- env assignments...]
    local file=$1 camera=$2; shift 2
    local flags=() envs=()
    while (( $# )) && [[ $1 != -- ]]; do flags+=("$1"); shift; done
    (( $# )) && shift
    envs=("$@")
    echo "== $file"
    env STAHL_NIGHT=clear STAHL_ERA=led "${envs[@]}" "$bin" --headless --camera "$camera" \
        --width 2560 --height 1440 --frames "$frames" --out "$out/$file" "${flags[@]}" \
        | grep -E "^Wrote" || true
}

film=(--preset film)

for camera in shulman terrace pool interior house aerial grid skyline overview hills cantilever plan; do
    render "$camera.png" "$camera" "${film[@]}"
done
for camera in shulman skyline; do
    render "$camera-hazy.png" "$camera" "${film[@]}" -- STAHL_NIGHT=hazy
done
render shulman-sodium.png shulman "${film[@]}" -- STAHL_ERA=sodium
render shulman-1960.png shulman "${film[@]}" -- STAHL_ERA=1960
render dusk-terrace.png terrace "${film[@]}" --scene stahl-dusk
# Real time: what the window shows on this camera, at the scale it settles at.
render realtime-high-shulman.png shulman --preset high --set renderScale=$realtime_scale --set dynres=0
# Debug views, on the same camera as the matching still.
render view-gi-interior.png interior "${film[@]}" --view gi
render view-fog-terrace.png terrace "${film[@]}" --view fog -- STAHL_NIGHT=hazy
