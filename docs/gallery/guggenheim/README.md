# Guggenheim gallery

Pictures of the Guggenheim rotunda scene, made with
`scripts/render-guggenheim-gallery.sh`.

- Every picture is 2560 x 1440, 8-bit PNG, rendered off-screen over 64 frames.
- All use the `film` preset, except `realtime-high-rotunda.png`, which uses the
  real-time `high` preset.
- It is night and the museum is closed. The only light is the exhibition:
  fluorescent tubes in Dan Flavin's colours, and what they bounce off the
  white walls.
- Every camera is set to f/5.6, 1/40 s, ISO 400, white balance 5200 K.

Make all of them again (about 8 minutes on an M2):

```sh
scripts/render-guggenheim-gallery.sh        # writes into docs/gallery/guggenheim/
```

Make one picture, from the repository root after `swift build -c release`:

```sh
.build/release/Guggenheim --headless --width 2560 --height 1440 --frames 64 \
    --preset film --camera across --out docs/gallery/guggenheim/across.png
```

| Picture | Camera | Shows |
|---|---|---|
| `rotunda.png` | `rotunda` | Coming in from the entrance: the pink column, the three ground floor works, the bays above |
| `spiral.png` | `spiral` | From the floor up the bands of the ramp to the dome |
| `up.png` | `up` | Lying beside the column, looking straight up |
| `ramp.png` | `ramp` | Walking up the third turn |
| `across.png` | `across` | At the parapet of the fourth turn, across the void |
| `bay.png` | `bay` | One bay's four tubes, straight on |
| `top.png` | `top` | From the top of the ramp down to the floor |
| `monument.png` | `monument` | Seven white tubes, after the "monument" for V. Tatlin |
| `barrier.png` | `barrier` | The green barrier across the rotunda floor |
| `realtime-high-rotunda.png` | `rotunda` | The first picture as the window draws it |
