# Nightfall gallery

Pictures of the Stahl House scene, made with `Scripts/render-gallery.sh`.

- Every picture is 2560 x 1440, 8-bit PNG, rendered off-screen over 64 frames.
- All use the `film` preset, except `realtime-high-shulman.png`, which uses
  the real-time `high` preset.
- Unless the table says otherwise, the night is `clear` (a near-full moon,
  about 20 km visibility) and the street lights are white LEDs (`STAHL_ERA=led`).

Make all of them again (about 25 minutes on an M2):

```sh
Scripts/render-gallery.sh            # writes into docs/gallery/
```

Make one picture, from the repository root after `swift build -c release`:

```sh
STAHL_NIGHT=clear STAHL_ERA=led .build/release/StahlHouse --headless --width 2560 --height 1440 --frames 64 \
    --preset film --camera shulman --out docs/gallery/shulman.png
```

For the others, change the camera, the variables and the flags as the tables
show. Each camera brings its own exposure and white balance
(`Sources/StahlHouse/Content/StahlCameras.swift`), so nothing else is needed.

## Every camera, clear night

| Picture | What it shows | Camera |
|---|---|---|
| `shulman.png` | Julius Shulman's 1960 viewpoint: the fireplace on the left, the living room, and the city through the glass corner. | `shulman` |
| `terrace.png` | Over the lit pool and the diving board to the city, its boulevards running to the horizon. | `terrace` |
| `pool.png` | Low over the water, looking back at both wings; the pool lamp and the house lights shimmer in the ripples. | `pool` |
| `interior.png` | The living room seen from beside the fireplace; the globe lamps show up again as reflections in the glass. | `interior` |
| `house.png` | The whole house from above the pool side, with the neighbours' lit windows on the hill behind. | `house` |
| `aerial.png` | From above and behind the house, over the roof and pool to the basin, with Downtown on the horizon at the left. | `aerial` |
| `grid.png` | A 135 mm lens looking down N. Sweetzer Ave to the horizon. | `grid` |
| `skyline.png` | A 200 mm lens on Downtown, with the nearer street lights blurred out of focus. | `skyline` |
| `overview.png` | The whole basin from high up, its street grid drawn in lights. | `overview` |
| `hills.png` | From the east end of the living wing across the hillside and the neighbours' houses to the city (a camera for checking the model). | `hills` |
| `cantilever.png` | From the slope below, up at the living room that hangs out over the hill on its concrete beams (a camera for checking the model). | `cantilever` |
| `plan.png` | Straight down on the house from 120 m; little more than the lit pool shows, because the roof is dark (a camera for checking the model). | `plan` |

## Other nights, other street lights, dusk

| Picture | What it shows | Camera, variables and flags |
|---|---|---|
| `shulman-hazy.png` | Shulman's view on the hazy night: no moon, about 9 km visibility, and a low cloud deck lit from below by the city. | `shulman`, `STAHL_NIGHT=hazy` |
| `skyline-hazy.png` | Downtown on the hazy night: the towers fade into the haze, and city light reflected off the clouds turns the sky brown. | `skyline`, `STAHL_NIGHT=hazy` |
| `shulman-sodium.png` | Shulman's view with the city lit by orange sodium lamps, as it was from about 1975 to 2010. | `shulman`, `STAHL_ERA=sodium` |
| `shulman-1960.png` | Shulman's view with the city lit as in 1960: fewer lights, bluish mercury-vapour street lamps and no high-rises. | `shulman`, `STAHL_ERA=1960` |
| `dusk-terrace.png` | The terrace at dusk, with the sun low in the west lighting the city and the water reflecting the sky. | `terrace`, `--scene stahl-dusk` |

## Real time

| Picture | What it shows | Camera and flags |
|---|---|---|
| `realtime-high-shulman.png` | What the window shows on this camera: the `high` preset at render scale 0.44, the scale dynamic resolution settles at here when standing still (`docs/PERFORMANCE.md`). Compare it with `shulman.png`. | `shulman`, `--preset high --set renderScale=0.44 --set dynres=0` |

## Debug views

| Picture | What it shows | Camera, variables and flags |
|---|---|---|
| `view-gi-interior.png` | Only the indirect light, the light that has bounced off other surfaces first, in the living room. | `interior`, `--view gi` |
| `view-fog-terrace.png` | The fog on the hazy night. Left half: the light the fog scatters towards the camera. Right half: how much light gets through the fog (white is clear). | `terrace`, `--view fog`, `STAHL_NIGHT=hazy` |
