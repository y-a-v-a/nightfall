#!/bin/zsh
# stability.sh — measure frame-to-frame flicker of the real-time tier.
#
#   Scripts/stability.sh <out-dir> [extra StahlHouse flags...]
#
# For each camera, renders 96 frames headless at 2560x1440 with the `high`
# preset at a fixed render scale (RENDER_SCALE, default 0.4: where dynamic
# resolution sits on the heavy views), once standing still and once moving
# (a slow pan), and analyses the last 32 frames
# (`--stability`, Sources/StahlHouse/Stability.swift). The content's own
# animation (fire, twinkle) is frozen and grain and dither are off, so what is
# left is the renderer's own flicker. The water's waves and the clouds still
# move.
#
# Writes <out-dir>/<camera>_<still|motion>/{last,flicker,stddev}.png and
# stats.tsv, and prints one table: the mean flicker (8-bit levels of luma,
# second difference in time) over the whole frame and in named crops.
#
# Environment: CAMERAS (space list), RENDER_SCALE, FRAMES (96), ANALYSE (32),
# BIN (default .build/release/StahlHouse).
set -euo pipefail
root=${0:A:h:h}
out=${1:?usage: stability.sh out-dir [flags]}
shift
bin=${BIN:-$root/.build/release/StahlHouse}
[[ -x $bin ]] || (cd $root && swift build -c release)
mkdir -p $out

# Crops (output pixels at 2560x1440) that show the known trouble spots.
crops_for() {
    case $1 in
    shulman)  echo "city=1700,720,400,260 panes=150,700,560,300 floor=0,1100,1300,340 ceiling=750,0,1300,500" ;;
    interior) echo "globes=500,320,700,500 fire=2200,1000,360,440 city=0,580,1100,200 floor=400,1000,1600,440 ceiling=0,0,1100,250" ;;
    pool)     echo "water=0,880,2560,560 glass=0,400,1800,500 roof=0,0,2560,400" ;;
    terrace)  echo "city=0,520,2560,240 water=500,880,2000,560" ;;
    house)    echo "pool=800,760,800,300 windows=500,620,1800,250 hills=0,0,2560,600" ;;
    *)        echo "" ;;
    esac
}

summary=$out/summary.tsv
printf 'camera\tmotion\tcrop\tflicker_mean\tflicker_p99\tstddev_mean\n' > $summary
for camera in ${=CAMERAS:-shulman interior pool terrace house}; do
    for motion in still motion; do
        dir=$out/${camera}_$motion
        args=(--headless --preset high --camera $camera --width 2560 --height 1440
              --frames ${FRAMES:-96} --stability ${ANALYSE:-32} --stability-out $dir
              --set renderScale=${RENDER_SCALE:-0.4} --set grain=0 --set dither=0 --set freeze=1)
        for c in ${=$(crops_for $camera)}; do args+=(--crop $c); done
        # Moving: a slow pan (the centre moves 2 whole output pixels a frame), turning only, so
        # the analysis can warp the earlier frames onto the current one and cancel the honest motion.
        [[ $motion == motion ]] && args+=(--pan ${PAN:-2})
        $bin $args "$@" > $dir.log 2>&1 || { cat $dir.log; exit 1; }
        tail -n +2 $dir/stats.tsv | while IFS=$'\t' read -r crop fm fp fo dm sm sp; do
            printf '%s\t%s\t%s\t%s\t%s\t%s\n' $camera $motion $crop $fm $fp $sm >> $summary
        done
    done
done
column -t -s $'\t' $summary
