# Nightfall gallery

Stills of the Stahl House scene, rendered with `Scripts/render-gallery.sh`.
All images are 2560 x 1440, 8-bit PNG, film tier, 64 frames.
Unless noted, the night is `clear` and the lighting era is `led`.

Re-render everything with:

```sh
Scripts/render-gallery.sh            # writes into docs/gallery/
```

Each image on its own (run from the repository root after `swift build -c release`):

| Image | What it shows | Command |
|---|---|---|
| `shulman.png` | Shulman's 1960 viewpoint: living room and the basin | `STAHL_NIGHT=clear STAHL_ERA=led .build/release/StahlHouse --headless --camera shulman --preset film --width 2560 --height 1440 --frames 64 --out docs/gallery/shulman.png` |
| `terrace.png` | Over the pool to the city | `STAHL_NIGHT=clear STAHL_ERA=led .build/release/StahlHouse --headless --camera terrace --preset film --width 2560 --height 1440 --frames 64 --out docs/gallery/terrace.png` |
| `pool.png` | Low over the water, back at both wings | `STAHL_NIGHT=clear STAHL_ERA=led .build/release/StahlHouse --headless --camera pool --preset film --width 2560 --height 1440 --frames 64 --out docs/gallery/pool.png` |
| `interior.png` | Living room by the fireplace, out through the glass corner | `STAHL_NIGHT=clear STAHL_ERA=led .build/release/StahlHouse --headless --camera interior --preset film --width 2560 --height 1440 --frames 64 --out docs/gallery/interior.png` |
| `house.png` | The whole house from above the pool side | `STAHL_NIGHT=clear STAHL_ERA=led .build/release/StahlHouse --headless --camera house --preset film --width 2560 --height 1440 --frames 64 --out docs/gallery/house.png` |
| `aerial.png` | Above and behind the house, over the roof to the basin | `STAHL_NIGHT=clear STAHL_ERA=led .build/release/StahlHouse --headless --camera aerial --preset film --width 2560 --height 1440 --frames 64 --out docs/gallery/aerial.png` |
| `grid.png` | 135 mm down N. Sweetzer Ave to the horizon | `STAHL_NIGHT=clear STAHL_ERA=led .build/release/StahlHouse --headless --camera grid --preset film --width 2560 --height 1440 --frames 64 --out docs/gallery/grid.png` |
| `skyline.png` | 200 mm on Downtown | `STAHL_NIGHT=clear STAHL_ERA=led .build/release/StahlHouse --headless --camera skyline --preset film --width 2560 --height 1440 --frames 64 --out docs/gallery/skyline.png` |
| `overview.png` | The whole basin from high up | `STAHL_NIGHT=clear STAHL_ERA=led .build/release/StahlHouse --headless --camera overview --preset film --width 2560 --height 1440 --frames 64 --out docs/gallery/overview.png` |
| `shulman-hazy.png` | Shulman view on the hazy night (no moon, low cloud) | `STAHL_NIGHT=hazy STAHL_ERA=led .build/release/StahlHouse --headless --camera shulman --preset film --width 2560 --height 1440 --frames 64 --out docs/gallery/shulman-hazy.png` |
| `terrace-hazy.png` | Terrace on the hazy night | `STAHL_NIGHT=hazy STAHL_ERA=led .build/release/StahlHouse --headless --camera terrace --preset film --width 2560 --height 1440 --frames 64 --out docs/gallery/terrace-hazy.png` |
| `shulman-sodium.png` | Shulman view, city lit by sodium lamps | `STAHL_NIGHT=clear STAHL_ERA=sodium .build/release/StahlHouse --headless --camera shulman --preset film --width 2560 --height 1440 --frames 64 --out docs/gallery/shulman-sodium.png` |
| `shulman-1960.png` | Shulman view, city as lit in 1960 | `STAHL_NIGHT=clear STAHL_ERA=1960 .build/release/StahlHouse --headless --camera shulman --preset film --width 2560 --height 1440 --frames 64 --out docs/gallery/shulman-1960.png` |

Each camera's exposure, white balance and (for `shulman`) the double exposure of the
far city come from the camera itself (`Sources/StahlHouse/Content/StahlCameras.swift`),
so these commands need no extra settings.
