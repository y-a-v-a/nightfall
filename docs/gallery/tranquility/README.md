# Tranquility Base gallery

Pictures of the Apollo 11 landing site scene, made with
`scripts/render-tranquility-gallery.sh`.

- Every picture is 2560 x 1440, 8-bit PNG, rendered off-screen over 64 frames.
- All use the `film` preset, except `realtime-high-hero.png`, which uses the
  real-time `high` preset.
- The day is the morning of the moonwalk: the sun 14° above the eastern
  horizon, the Earth 59° up in the west. The night pictures use
  `TRANQ_TIME=night`: earthlight (about 12 lux, bluish, from the Earth 59° up in
  the west, with short sharp shadows), stars and the visitors' two
  work lights.

Make all of them again (about 15 minutes on an M2):

```sh
scripts/render-tranquility-gallery.sh        # writes into docs/gallery/tranquility/
```

Make one picture, from the repository root after `swift build -c release`:

```sh
.build/release/Tranquility --headless --width 2560 --height 1440 --frames 64 \
    --preset film --camera hero --out docs/gallery/tranquility/hero.png
```

Each camera brings its own exposure (f/8, 1/250 s, ISO 160 in daylight, as on
the surface in 1969; f/2, 1/2 s, ISO 400 at night).

## The site by day

| Picture | What it shows | Camera |
|---|---|---|
| ![hero](hero.png) | Where we stopped: the descent stage from the south-east, our companion in front (the photographer, whose view this is, stands just behind the lens) | `hero` |
| ![overview](overview.png) | The site from 30 m up: the stage, the tracks, the experiments to the south, the two of us and our long shadows | `overview` |
| ![lander.hero](lander.hero.png) | The descent stage | `lander.hero` |
| ![lander.ladder](lander.ladder.png) | The ladder leg from the west-south-west, into the sun: the west face in the stage's own shadow, the ladder down the forward strut, the porch and its handrails above, the MESA folded down on the left (the plaque is the pale band on the strut behind the lower rungs, too small to read from here: see `lander.plaque`) | `lander.ladder` |
| ![lander.plaque](lander.plaque.png) | The plaque | `lander.plaque` |
| ![lander.pad](lander.pad.png) | A footpad in the soil, the contact probe bent under it | `lander.pad` |
| ![easep](easep.png) | The seismometer, the retroreflector beyond it, and Eagle | `easep` |
| ![lrrr](lrrr.png) | The laser retroreflector, still in use | `lrrr` |
| ![flag](flag.png) | The flag, blown over at lift-off and bleached by the sun | `flag` |
| ![flag.close](flag.close.png) | The cloth close up: bleached evenly, the stripes a dull brick red and the canton a greyed navy, the fifty stars plain; thin nylon lying slack in long narrow folds with sharp crests, a few fallen over and a few pinched, each casting a thin black line of shadow in the low sun; light grey dust in the valleys and along the edges, the hems stitched double and standing a little off the soil in places, soil drifted over a stretch of the bottom hem; the folded-back corner shows the greyer back of the print | `flag.close` |
| ![tv](tv.png) | The TV camera on its stand, at the end of the cable | `tv` |
| ![jettison](jettison.png) | What was thrown out of the hatch before lift-off: the backpacks, the overshoes, the LiOH canisters and trash bags, each settled into the soil | `jettison` |
| ![jettison.sun](jettison.sun.png) | The sunlit edge of the pile, looking south out of the stage's shadow: a LiOH canister and the conveyor strap, a trash bag, a backpack on its side | `jettison.sun` |
| ![overshoes](overshoes.png) | The second pair of lunar overshoes, thrown out onto the sunlit soil past the stage’s shadow: one on its side, its grey-blue silicone ribs worn and filmed with dust, the grooves between them packed unevenly with the soil that made the prints; one on its sole, the Chromel-R upper slumped and creased, its fine metal weave an even dull sheen, the seams stitched, a webbing strap trailing from it onto the soil; each pressed into the soil with a dent and a low lip | `overshoes` |
| ![tools.close](tools.close.png) | The tongs and the gnomon left by the equipment bay, looking down on them in the sunlit band between the strut shadows: the tongs flat on the soil, the gnomon on two legs with its rod fallen on its gimbal | `tools.close` |
| ![ground.bootprint](ground.bootprint.png) | One bootprint (after AS11-40-5878) | `ground.bootprint` |
| ![ground.upsun](ground.upsun.png) | The ground looking into the sun | `ground.upsun` |
| ![ground.littlewest](ground.littlewest.png) | From Little West's rim, 60 m east, back to the stage through a 100 mm lens | `ground.littlewest` |
| ![ground.lroc](ground.lroc.png) | The site from straight above, as the Lunar Reconnaissance Orbiter sees it | `ground.lroc` |
| ![earth](earth.png) | The Earth through a 600 mm lens, framed on its gibbous sunlit part, the night side black: the Pacific’s weather of a July day, lit for this sun and this view, soft, wispy cloud masses with their tops shaded and shadowed near the terminator, a curved arc where the light fades out over a few degrees, warm at its very edge and lingering on the highest cloud tops, the sun’s compact glint on a calm patch of open sea, frontal bands trailing from the southern storm track’s depressions, a typhoon’s spiral, the ITCZ’s clusters, stratocumulus decks, clear subtropical highs, Australia’s red interior with its ranges, salt lakes and greener coasts, the mountains of New Guinea, and a thin blue limb on the lit side | `earth` |
| ![earthrise](earthrise.png) | The Earth in its true place, 59° up in the west, over the descent stage's top edge through a 70 mm lens, from low off the sunlit aft face: a taped bundle of black blanket on the deck's corner, the amber foil's crinkle in full sun, the outrigger's sagging, quilted black sleeve and the tied bundle at its end, the aft leg's strut in taut gold film with silver tape bands, and the gibbous Earth above them (after AS11-40-5924, whose ascent stage left in 1969) | `earthrise` |

## The visitors

| Picture | What it shows | Camera |
|---|---|---|
| ![visitor-companion](visitor-companion.png) | Our companion by the marker stake | `visitor-companion` |
| ![visitor-visor](visitor-visor.png) | The site in the visor: the stage, our stake and his own long shadow, curved by the gold | `visitor-visor` |
| ![visitor-shadow](visitor-shadow.png) | Our own shadow, looking down-sun from just in front of the photographer's visor, the ground brightest round its head (the soil's opposition surge, a broad glow rather than a sharp halo); the camera case pressed into the soil beside it | `visitor-shadow` |

## Night

| Picture | What it shows | Camera |
|---|---|---|
| ![night-hero](night-hero.png) | The stage under the work lights, the stars over it; the north-east light behind us floods the near soil and fills the earthlight's short shadows | `hero` |
| ![night-visitor-night](night-visitor-night.png) | The same from further east | `visitor-night` |
| ![night-overview](night-overview.png) | The site from above, by earthlight: the soil a cool blue-grey, the visitors' and the stage's short shadows falling east, away from the Earth 59° up in the west, the work lights' warm pools round them | `overview` |
| ![night-easep](night-easep.png) | The LRRR by earthlight, the south-east work light's pool spreading over the soil towards the stage and falling off into the dark | `easep` |

## Real time

| Picture | What it shows | Camera |
|---|---|---|
| ![realtime-high-hero](realtime-high-hero.png) | The `hero` view as the real-time `high` preset draws it | `hero` |
