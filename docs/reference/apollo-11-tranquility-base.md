# Apollo 11, Tranquility Base, as left on 21 July 1969: build reference

The goal of this document: let a programmer build the Apollo 11 landing site in a real-time renderer, procedurally and in metres. That means the descent stage of the lunar module (LM) "Eagle" after the ascent stage left, everything else the crew left on the surface, the terrain within about 300 m, and the Sun and Earth in the sky. It also covers what a visitor would see today.

## How to read the tags

Every number carries one of three tags:

- **[S: KEY]**: taken from a source. KEY points to a URL in section 9.
- **[C: …]**: I calculated it from sourced data. The method is given.
- **[E: …]**: my estimate, mostly from photographs. The method is given. Treat these as adjustable and use the tolerance.

Feet and inches are converted at 1 ft = 0.3048 m and 1 in = 25.4 mm.

## Coordinate frame used everywhere

- **Origin** = the centre of the LM descent stage, projected onto the ground. That is the point under the middle of the descent engine nozzle. **Y = 0** is the local ground surface at that point.
- **+X = east, +Y = up, +Z = south.** This is right-handed. Looking along +Z means looking south.
- **Bearings** are compass degrees from true (selenographic) north, clockwise: 0 = north, 90 = east, 180 = south, 270 = west.
- **Bearing to direction vector**: for bearing β, the horizontal unit vector is `(sin β, 0, −cos β)`.
- **Bearing + distance to position**: X = d·sin β, Z = −d·cos β.
- **Sun or Earth direction from azimuth A and elevation h**: `(cos h · sin A, sin h, −cos h · cos A)`.
- **Selenographic position of the origin**: 0.67408° N, 23.47297° E (mean Earth / polar axis frame). **[S: CAT]**
- **LM rotation**: the LM's +Z axis (forward: the hatch, porch and ladder) points to bearing **256.7°** (west-south-west). The LM's +Y axis (the LM pilot's right-hand side) points to **346.7°** (north-north-west). **[C: the LM sat "rotated 13.3° counterclockwise from east–west" [S: VP-PHOTOGRAM]. The +Z axis faced west along the approach, and the Mission Report yaw is +13.3°, counter-clockwise seen from above [S: ALSJ-POST]. So 270° − 13.3° = 256.7°. My own measurement of the four footpads on Pietrobon's map gives yaws of 11.3–13.6° (mean 12.5°), so +Z at 256.4–258.7° [S: VP-MAP], [C]. Use 256.7° ± 1.5°. The ALSJ and the Preliminary Science Report call +Y "north" and −Y "south", and −Z "east" [S: ALSJ-IMG].]**

LM axis directions in this frame (unit vectors, horizontal):

| LM axis | Bearing | Vector (x, z) | Common name in the ALSJ |
|---|---|---|---|
| +Z (ladder, porch, hatch) | 256.7° | (−0.973, +0.230) | "west" or "ladder" strut/footpad |
| −Z | 76.7° | (+0.973, −0.230) | "east" strut/footpad |
| +Y (LM pilot's side, Aldrin) | 346.7° | (−0.230, −0.973) | "north" strut/footpad |
| −Y (commander's side, Armstrong) | 166.7° | (+0.230, +0.973) | "south" strut/footpad |

---

## 1. Site

| Item | Value | Tag |
|---|---|---|
| Region | South-western Mare Tranquillitatis, about 50 km from the nearest highland material | [S: PSR] |
| LM descent stage | 0.67408° N, 23.47297° E | [S: CAT] |
| LRRR | 0.67337° N, 23.47293° E | [S: CAT] |
| Other published LM positions | 0°41'15" N, 23°26'00" E (Mission Report); 0.674° N, 23.473° E; Houston's real-time estimate was 0.799° N, 23.46° E | [S: ALSJ-POST] |
| Warning | The NASA catalogue's heading "0.41° N, 23.26° E" is degrees-and-minutes (0°41', 23°26') printed as decimals. Do not use it. | [S: CAT], [C] |
| Touchdown | 20 July 1969, 20:17:40 UTC (GET 102:45:40, launch at 13:32:00 UTC on 16 July) | [S: ALSJ-LAND] |
| EVA | Hatch open about 02:39 UTC on 21 July; first step 02:56:15 UTC (GET 109:24:15); hatch closed 05:11:13 UTC (GET 111:39:13) | [S: ALSJ-CLS], [C: GET + 16 July 13:32:00 UTC] |
| Lift-off | GET 124:22:00, so 21 July 1969, 17:54:00 UTC | [S: ALSJ-LAUNCH], [C] |
| Moon radius | 1737.4 km (volumetric mean). The local radius at the site was not checked; it lies a few km below the mean, which changes nothing below at the 0.1 % level. | [S: NSSDC-MOON] |
| Gravity | 1.62 m/s² | [S: NSSDC-MOON] |
| Distance to the horizon on a smooth sphere | 2.36 km for eye height 1.6 m, 2.43 km for 1.7 m, 3.3 km for the descent-stage deck (3.2 m) | [C: d = √(2Rh), R = 1737.4 km] |
| Drop of the surface below the horizontal line | 0.29 m at 1 km, 2.9 m at 3.2 km; in general y_drop = d² / (2R) | [C] |
| Diurnal surface temperatures at the equator | 95 K to 390 K | [S: NSSDC-MOON] |

### 1.1 The LM's landed attitude and the local slope

| Item | Value | Tag |
|---|---|---|
| Pitch | +4.4° (the LM is "tilted back": the +Z side is higher, the top leans toward −Z, bearing ≈ 77°). Houston and the crew called it "pitched up about 4-1/2 degrees". | [S: ALSJ-POST] |
| Roll | +0.5° (Aldrin's side, +Y, slightly higher) | [S: ALSJ-POST] |
| Yaw | +13.3°, counter-clockwise from the planned west-facing heading ("yawed 13 degrees left") | [S: ALSJ-POST] |
| Combined tilt of the LM vertical axis | 4.43° toward bearing ≈ 83° (top leaning east) | [C: vector sum of 4.4° toward 76.7° and 0.5° toward 166.7°] |
| Landing-gear stroke | Primary strut 0 to 1 in (0–25 mm); "all the struts are about equally stroked" | [S: PSR] |
| Footpad penetration | 1 to 3 in (25–75 mm) into the soil left after engine erosion | [S: PSR] |
| What this means for the ground | Because the gear barely stroked, the tilt is the slope of the ground under the footpads. The ground rises toward the west (the +Z pad) at about 4.4°. Over the 8.5 m pad span that is about 0.65 m of height difference. The crew still called it "a very level place". The ALSJ notes that the terrain rises toward the west, which made the post-landing LM shadow only about 20 m long instead of 35 m. | [C], [S: PSR], [S: ALSJ-POST] |
| Modelling advice | Use a plane y = −0.077·x (rising to the west) within ~10 m of the LM, and blend it out to the general level by ~30 m. The tilt is local, not regional. | [E: tolerance ±1.5° on slope, ±0.3 m on the pad height difference] |
| Approach and drift | The LM came in heading west. In the last seconds it drifted left (south, −Y) at about 2.1 ft/s (0.64 m/s) with 1.7 ft/s (0.52 m/s) vertical speed. The −Y probe made a gouge that ends under the engine bell. | [S: ALSJ-LAND], [S: ALSJ-IMG 5921] |

---

## 2. Sun and Earth seen from the site

All values below were computed with JPL DE421 and the IAU lunar mean-Earth frame (`MOON_ME_DE421`) at 0.67416° N, 23.47314° E, using the Skyfield library. **[C: method; kernels from NAIF]** Two checks against published values: the ALSJ quotes JPL Horizons for 21:34:42 UTC on 20 July (Sun elevation 11.37°, azimuth 88.81°) and for 04:14 UTC on 21 July (Earth 59.07° at azimuth 273.11°, Sun 14.74° at azimuth 88.84°). My values agree within 0.05°. **[S: ALSJ-POST], [S: ALSJ-IMG 5903]**

### 2.1 Sun

| Moment (UTC) | Elevation | Azimuth | Direction vector (x, y, z) |
|---|---|---|---|
| Touchdown, 20 July 20:17:40 | 10.70° | 88.81° | (0.982, 0.186, −0.020) |
| Hatch open, 21 July 02:39:33 | 13.95° | 88.83° | (0.970, 0.241, −0.020) |
| First step, 02:56:15 | 14.09° | 88.84° | (0.970, 0.243, −0.020) |
| Flag, about 03:41 | 14.47° | 88.84° | (0.968, 0.250, −0.020) |
| Hatch closed, 05:11:13 | 15.23° | 88.84° | (0.965, 0.263, −0.020) |
| Lift-off, 17:54:01 | 21.71° | 88.89° | (0.929, 0.370, −0.018) |

The Sun rises about 0.51° per hour, almost due east (1.2° north of east). **[C]**

| Item | Value | Tag |
|---|---|---|
| Sun–Moon distance | 1.0153 AU (Earth near aphelion) | [C] |
| Solar angular diameter | 0.525° | [C] |
| Solar irradiance at the Moon | 1320 W/m² (1361 W/m² at 1 AU scaled by 1/1.0153²) | [S: NSSDC-MOON], [C] |
| Solar illuminance at the Moon | ≈124,000 lx (128,000 lx at 1 AU, scaled) | [S: SUNLIGHT], [C] |
| Sky | Black. No scattering. Stars were not visible to the crew in daylight; ignore them for sunlit exposures. | [E] |
| Shadow lengths | At 14° a 1 m object casts a 4.0 m shadow; the full LM (7.0 m) cast ~28 m on level ground; the descent stage alone (3.2 m) casts ~13 m at 14° and ~8 m at lift-off elevation. | [C] |

### 2.2 Earth

| Moment (UTC) | Elevation | Azimuth | Distance | Angular diameter | Phase angle | Illuminated fraction |
|---|---|---|---|---|---|---|
| Touchdown 20:17:40 | 59.22° | 272.20° | 387,939 km | 1.882° | 69.8° | 0.672 |
| First step 02:56:15 | 59.09° | 272.96° | 386,588 km | 1.889° | 73.1° | 0.645 |
| Hatch closed 05:11:13 | 59.05° | 273.22° | 386,121 km | 1.891° | 74.2° | 0.636 |
| Lift-off 17:54:01 | 58.87° | 274.63° | 383,398 km | 1.904° | 80.6° | 0.582 |

[C: Skyfield, DE421] Earth direction vector at first step: (−0.513, 0.858, −0.027). Earth hardly moves in the lunar sky; only libration shifts it.

**What the Earth looks like (at the first step, 02:56 UTC):**

- A **waning gibbous Earth, 64–65 % lit** (its lit fraction falls through the EVA), high in the west. (Seen from Earth, the Moon was a waxing crescent, about two days before first quarter.) **[C]**
- **The lit limb points straight up, toward the zenith**, 4° to the right of "up" for an observer facing the Earth (west). The terminator is a half-ellipse across the lower part of the disc; the dark part is the side toward the western horizon. This follows from the geometry: the Sun is low in the east, Earth high in the west, so the great circle from Earth to Sun passes through the zenith. **[C]**
- **Earth's north pole points about 70° clockwise from "up"** (up and to the right, toward lunar north) for an observer facing the Earth. **[C: ICRF pole rotated into the local frame]**
- **Sub-Moon point on Earth**: 6.0° S, 153.1° W (central Pacific). **Sub-solar point**: 20.5° N, 137.5° E. **[C]**
- **Visible and sunlit**: the western and central Pacific, Hawaii (near the disc centre), Australia, New Zealand, Japan, eastern Siberia, Alaska, Indonesia and the coast of China, the US west coast in late afternoon. **Visible but on the night side**: Texas and the rest of North America east of the Rockies, Central America. **Hidden**: South America, Africa, Europe, India. **[C: angular distances from the sub-Moon and sub-solar points]**
- The ALSJ confirms: in AS11-40-5923, "Australia is in sunlight on the left side of the Earth image" (with the camera tilted). **[S: ALSJ-IMG]**
- At touchdown (20:18 UTC) the disc was centred on South America (4.3° S, 56.3° W) instead; at lift-off on the Atlantic (9.7° S, 10.9° W). If you render a single moment of the EVA, use the first-step values. **[C]**

### 2.3 Earthlight on the Moon

Formula (Lambert sphere approximation):

`E_earth = E_sun · p · (R_E / d)² · Φ(α)`, with `Φ(α) = (sin α + (π − α) cos α) / π`

where p = 0.434 (Earth's visual geometric albedo) **[S: NSSDC-EARTH]**, R_E = 6371 km, d = Earth–Moon distance, α = Earth's phase angle seen from the Moon.

| Earth phase | Φ | Earthlight on the site (E_sun = 124 klx, d = 386,600 km) |
|---|---|---|
| Full (α = 0°) | 1.000 | 14.6 lx |
| 75 % lit (α = 60°) | 0.609 | 8.9 lx |
| **During the EVA, 64.5 % lit (α = 73.1°)** | **0.477** | **≈7.0 lx** |
| Half (α = 90°) | 0.318 | 4.7 lx |
| 25 % lit (α = 120°) | 0.109 | 1.6 lx |

[C] Earth's real phase curve differs from a Lambert sphere because of clouds, ocean glint and Rayleigh scattering; treat the values as ±30 %. **[E]** Earthlight is about 1/18,000 of sunlight. It only matters inside shadows that face west (the sunlit-side shadows of the LM face west, toward the Earth). It is bluish-white, unlike the neutral sunlight. **[E]**

---

## 3. Terrain

### 3.1 Regolith: colour, albedo, photometry

| Item | Value | Tag |
|---|---|---|
| Colour as the crew saw it | Down-Sun (near zero phase): "light, chalky gray with a tan shade". At 90° to the sunline: "darker ashen gray with no apparent tan shades". Close up, the fine soil: "charcoal-gray to gray-cocoa ... similar to that of a graded lead pencil". Rock surfaces look lighter grey than the soil; freshly broken rock is very dark grey. | [S: PSR, Crew Observations] |
| Soil layers (top down) | (1) under 3 mm: light-grey to tannish-grey dust; (2) about 6 mm: dark-grey caked zone that cracks 13–15 cm from where force is applied; (3) 50–150 mm: soft, dark-grey to cocoa-grey sandy silt that holds slopes of about 70°; (4) firmer below. The surface is soft for 5–20 cm. | [S: PSR] |
| Grain size | "Dominantly sand to silt size"; "a powdery, graphite-like substance" | [S: PSR] |
| Regolith thickness | 3 to 6 m (about 5 m) | [S: PSR] |
| Normal albedo of the mare at the site | ≈0.08 (range 0.07–0.10). Mare Tranquillitatis is one of the darkest maria. | [E: typical dark-mare value; I did not find a site-specific measurement] |
| Reflectance (I/F) at 30° phase | ≈0.04–0.05 | [S: CE3 gives I/F 0.040 at 30° phase for the Chang'e-3 mare site, used here as an analogue] |
| Spectral colour | Lunar soils are "red": reflectance rises with wavelength. For linear-sRGB albedo use about **(0.095, 0.085, 0.072)**, ratio 1 : 0.89 : 0.76. That gives the faint brown-grey. Do not add saturation beyond this. | [E: from the general red slope of mare soils; tolerance ±0.01 per channel] |
| Opposition surge | Strong. The ground around the shadow of a head is much brighter ("bright halo around the shadow of Neil's helmet", AS11-40-5882 and 5930). Along the anti-Sun direction the scene washes out because every object hides its own shadow. | [S: ALSJ-IMG] |
| Limb darkening | None to speak of. A dark, porous surface scatters like a Lommel–Seeliger surface: brightness ∝ μ₀/(μ₀+μ) × phase function, not ∝ μ₀. | [E: standard behaviour; use Hapke below] |
| Hapke parameters for dark (mare) terrain | w = 0.12, h = 0.12, S(0) = 0.51, b = 0.41, c = 0.10, θ̄ = 8.1° (disk-resolved fit, Hapke 1984-type model, double Henyey–Greenstein phase function). For comparison, whole-Moon: w = 0.21, h = 0.07, S(0) = 0.71, b = 0.29, c = 0.39, θ̄ = 20°. | [S: HV87] |
| Hapke, LROC WAC (Sato et al. 2014) | Per-tile maps of w, b, c, B_S0, h_S at 643 nm; constants fixed at B_C0 = 0, h_C = 1.0, θ̄ = 23.657°, filling factor 1.0. Mean mare values are not printed in the README; read the map at the site if you need them. Do not mix parameters between the two models. | [S: SATO-README] |
| Practical shading recipe | Lommel–Seeliger with a phase function that peaks strongly near 0° (opposition) and is roughly flat from 20° to 90°, plus a sharp surge (half-width a few degrees). Tune the absolute level so the I/F at 30° phase is ~0.045. | [E] |

### 3.2 Soil disturbed by people and by the engine

| Zone | Look | Extent | Tag |
|---|---|---|---|
| Undisturbed mare | As above | Everywhere outside the zones below | [S: PSR] |
| **Engine-swept zone** | **Lighter** (higher albedo) than normal soil, smoother, with fine radial grooves and ridges. From orbit every Apollo landing site shows a bright halo. Close in, under the engine, the surface "had a singed and baked appearance" with a thin coherent crust, locally broken, and "a strong streaked pattern radiating from below the bell". Down-Sun, the streaks under the LM looked darker than the rest. | Visible radial sweep "extends at least several meters past the +Y footpad to the north"; in other directions it "does not appear to extend much past the footpads". Model a radial texture out to r ≈ 6 m (to ~10 m on the north side). | [S: PSR], [S: ALSJ-IMG 5858, 5870, 5916, 5918, 5921] |
| Orbital blast zone | Reflectance 3–12 % higher than surroundings at 30° phase. The average Apollo blast zone measures about 175 ± 60 m by 200 ± 27 m. | Model a very faint brightening (+5 %) fading out to r ≈ 90–100 m. | [S: CLEGG] (abstract figures), [S: CLEGG-ASCE] |
| **Trampled soil** | **Darker** than both the swept and the undisturbed soil, rougher, covered in bootprints. "The material disturbed by our walking or kicking was generally dark when contrasted with undisturbed material nearby." From orbit the trampled areas are 15–30 % darker than background at ~30° phase. | See section 5.9 for the map. | [S: PSR], [S: CLEGG] |
| Under the engine | No crater. Nozzle-to-ground clearance 18–20 in (0.46–0.51 m) measured from shadows; the crew said about 1 ft. The PSR interprets this as 4–6 in (10–15 cm) of erosion, or a slight mound. | Use a very shallow scoured dish, 0.1 m deep, 2–3 m wide, under the nozzle. | [S: PSR], [E: dish shape] |
| Mounds at the footpads | Each pad skidded south a little and pushed up a small mound of soil on its south side. "A suggestion of an initial pad imprint about half a pad diameter north" of the +Y pad. | Mound ~0.05–0.1 m high along the south rim of each pad. | [S: PSR], [S: ALSJ-IMG 5870, 5926], [E: mound height] |
| Cable scratches | The TV cable left "multiple tracks ... made by the individual cable loops scraping along the ground" from the MESA toward the TV. | Band ~0.5 m wide along the cable route. | [S: ALSJ-IMG 5872, 5873] |

### 3.3 Bootprints

| Item | Value | Tag |
|---|---|---|
| Print size | 33 cm long, 15 cm wide at the widest point | [S: VP-PHOTOGRAM], [S: ALSJ-IMG 5872] |
| Depth | 3 mm to 3 cm typically ("a fraction of an inch"); deeper on the soft rims of small craters | [S: PSR], [S: ALSJ-IMG 5943] |
| Walls | Hold angles of about 70°. The crust cracks into slabs 12–15 cm out from the print edge. | [S: PSR] |
| Tread | Flat-topped transverse ribs across the whole sole, with a smooth raised margin round the edge. I count about 11 ribs (±2) in AS11-40-5878, so a pitch of about 2.5 cm. One press article says eight ribs. | [E: count from the photograph], [S: WRAL] |
| Overshoe sole material | Blue silicone rubber (the print, not the colour, matters here) | [S: WRAL] |
| Sole area without ribs | About 65 in² (420 cm²); suited weight in lunar gravity about 64 lb (29 kg-force) | [S: PSR] |

### 3.4 Craters: statistics

| Item | Value | Tag |
|---|---|---|
| Crew description | "A relatively level plain cratered with a fairly large number of craters of the 5- to 50-foot variety", ridges "20, 30 feet high", "literally thousands of little, 1- and 2-foot craters" | [S: ALSJ-POST] |
| Most craters | Have low raised rims, most subdued, some sharp; small rimless craters merge into irregular shallow depressions; no alignment; small craters on the rims, walls and floors of larger ones | [S: PSR] |
| Equilibrium size–frequency distribution | Cumulative N(>r) = 0.0084 · r⁻² per m², r = crater radius in m (fit to the Apollo 15 mare site, 10 < r < 50 m). In diameter: **N(>D) ≈ 0.034 · D⁻² per m²**. Gault's laboratory estimate is ~2.5× higher (0.021 · r⁻²). The Apollo 11 mare surface is old (~3.6–3.8 Gyr) and in equilibrium for craters below some tens of metres. | [S: MINTON2019], [E: applying it to Apollo 11] |
| What that gives for a 300 × 300 m tile | About 3,000 craters ≥1 m, 30 ≥10 m, 3 ≥30 m (with Gault's value: 7,600 / 76 / 8) | [C] |
| Depth/diameter, fresh | 0.20–0.24 for fresh simple mare craters | [S: MINTON2019] |
| Depth/diameter, oldest still visible | ≈0.05 | [S: MINTON2019] |
| Depth/diameter at this site | Double crater ≈1 m deep for ~12–14 m (≈0.07–0.08); Little West 4 m for 33 m (0.12, flat floor at the base of the regolith). Small local craters are "approximately 1 m or less in depth". | [S: PSR], [C] |
| Recipe for the distribution of d/D | ~10 % fresh (0.15–0.2, sharp rims), ~40 % moderately degraded (0.08–0.15), ~50 % subdued (0.05–0.08, barely rimmed) | [E] |
| Rim height | Fresh rims ≈0.035 D. Crater C5 (≈200 m) has a fresh-rim height of about 7 m. | [S: VP-PHOTOGRAM], [C: 7/200] |
| Craters larger than ~20 m | Steep walls and flat floors or central humps, because they reach the base of the regolith (3–6 m). Blocks on the floor (Little West). | [S: PSR] |
| "Solder" blebs | Glassy, specular blebs 2–10 cm across in the bottoms of six or eight 1 m raised-rim craters. A nice detail for close-ups. | [S: PSR] |
| Troughs | Shallow linear troughs, a fraction of a centimetre to 1 cm deep, 0.5–3 cm wide, 3–50 cm long, 3–5 cm apart; one set trends NW, another NE to NNE. | [S: PSR] |

### 3.5 Rocks

| Item | Value | Tag |
|---|---|---|
| General | Unsorted debris from microscopic up to blocks 0.8 m wide near the LM. The LM landed between blocky rays from West Crater, in "a region ... relatively free of extremely coarse blocks". Coarse fragments are at least as abundant as at Surveyor 1. | [S: PSR] |
| Shapes | Rounded and angular; types: plain even-grained basalt, vesicular basalt, basalt with 1–5 % small white minerals, and breccia. Some apparent vesicles are micro-craters. Many rocks are partly buried; one "distributor cap" rock extended about a foot underground. Several boulders are split in two where they landed (AS11-40-5883, 5931, 5944). | [S: PSR], [S: ALSJ-IMG] |
| Fillets | Fine soil is banked against most rocks, larger on the uphill side. | [S: PSR] |
| Mapped rocks ≥0.5 m within 100 m | At least ~40, so N(≥0.5 m) ≳ 1.3 × 10⁻³ per m². At least ~18 are ≥1 m: N(≥1 m) ≳ 6 × 10⁻⁴ per m². These are lower bounds (only rocks visible in the photographs were mapped). | [C: count of the boulder list in S: VP-PHOTOGRAM] |
| Small rocks (5–20 cm) | Use a steep power law; a few per square metre of 2–5 cm, ~0.1–0.3 per m² of 10 cm. | [E: from the photographs, e.g. AS11-40-5878 and 5903] |

Individual rocks with positions (from Pietrobon's photogrammetric map, north up; distances match his list within ~1 m):

| Rock | x (m) | z (m) | Size (m) | Notes | Tag |
|---|---|---|---|---|---|
| gt7 | +5.3 | +2.3 | 0.7 | Closest boulder, ESE of the LM | [S: VP-MAP], [S: VP-PHOTOGRAM] |
| gt8 | +14.1 | +6.4 | 2 × 0.4 | Split, 10–15 cm gap | same |
| gt9 | +5.8 | +13.4 | 0.7 × 0.3 high | | same |
| gt10 | +6.9 | +14.9 | 1.0 × 0.4 high | | same |
| gt11 | −0.4 | +25.9 | 0.8 long, two halves 0.3–0.4 | The split boulder between LRRR and PSEP, <2 m north of the PSEP | same |
| gt2 | +10.8 | −24.4 | two halves of 0.5 | NE | same |
| f | −25.3 | −18.4 | 0.5 | ~10 m west of the TV | same |
| r1, r2, r3 | +21.9 / +22.2 / +23.2 | +21.6 / +23.4 / +25.4 | r2, r3: 0.7–0.8 long, 0.4 high | r3 sits on a 4.5 m crater | same |
| j2 | +46.2 | −10.2 | 0.9 × 0.5 | | same |
| gt13 | +49.0 | −27.5 | 1.0 × 0.35 high | | same |
| p (group) | +40.8 | +37.5 | largest 1 m, 0.5 high | | same |
| o | +39.8 | +47.3 | 0.8 × 0.4 high | | same |
| n | +48.7 | +43.2 | not given | | same |
| z | −20.6 | +46.0 | 0.8 × 0.3 high | | same |
| b | ~68 m, bearing not read | | 2.5 long E–W, 0.8 high | Largest boulder near the LM | [S: VP-PHOTOGRAM] |
| q1, q4, w1, w2 | 260–600 m, toward West Crater | | 2.5–4 m wide, 1.6–2 m high | Visible on the eastern skyline area | [S: VP-PHOTOGRAM] |

### 3.6 Named and mapped craters

Positions are crater centres. "VP map" = measured by me on Pietrobon's 2012 photogrammetric map (scale bar 20 m = 272 px, ±0.3 m reading error, plus the map's own ~1 m error).

| Crater | Centre x, z (m) | Diameter | Depth / rim | Notes | Tag |
|---|---|---|---|---|---|
| **Little West** (Armstrong's run) | **+68, −2** (±4) | **33 m** (ALSJ: "about 30 m"; LROC overlays suggest slightly elongated N–S, ~33 × 38 m) | **4 m deep** (Armstrong estimated 15–20 ft) | "Steep-walled, but shallow ... raised rim"; walls and rim of regolith; a pile of large angular blocks on the floor, slightly off centre. Its west rim is ~55 m from the LM; Armstrong's Pan 5 stood on the WSW rim at (+56.1, +8.6). LROC: "around 50 meters (164 feet) to the east of the LM". The rim stands above the level of the LM footpads (AS11-40-5961). | [S: PSR], [S: ALSJ-IMG], [S: LROC-484], [C: centre from Pan 5 position and radius, and from the LROC overlay [S: VP-LROC-OVERLAY]] |
| **Double Crater**, western (younger, sharper) component | **−19.3, +9.6** | 12 m (ALSJ caption) to 14 m (VP map) | ~1 m deep | Immediately WSW of the ladder, below Armstrong's window | [S: ALSJ-IMG 5852, 5881], [S: VP-MAP] |
| **Double Crater**, eastern (older, subdued) component | **−7.4, +12.9** | 10 m (ALSJ caption) to 13 m (VP map) | ~1 m deep; inner eastern wall 10–15° | Overlapped on its west by the younger one; a shallow lobe extends south | [S: ALSJ-IMG 5852], [S: VP-PHOTOGRAM], [S: VP-MAP] |
| Double Crater, PSR figure | — | "15 m long, 8 m wide, and 1 m deep" | | Conflicts with the photogrammetry (the two components together are ~25 m long). Use the VP map. | [S: PSR] |
| α (Pan 3 crater) | −2.6, −16.8 | 8 m | "not very deep" (sharp rim on the map) | North of the LM; Aldrin's Pan 3 stood on its south rim | [S: VP-MAP], [S: VP-PHOTOGRAM] |
| β | +22.2, +0.7 | 6.5 m | sharp rim | East | [S: VP-MAP] |
| γ | +7.2, +10.3 | 3 m | sharp | Aldrin walked over its rim carrying the EASEP (deep prints, AS11-40-5942/43) | [S: VP-MAP], [S: ALSJ-IMG] |
| ζ | +3.6, −5.5 | 4.4 m | shallow | Just NE of the +Y pad | [S: VP-MAP] |
| θ | −14.5, −24.5 | 5.3 m | sharp | NW, beyond the TV | [S: VP-MAP] |
| η | −21.2, −21.5 | 3.5 m | sharp | NW | [S: VP-MAP] |
| δ, ε | −1.5, +19.5 and −1.3, +22.9 | 2.3 m and 1.7 m | sharp | Either side of the LRRR | [S: VP-MAP] |
| ι | +12.5, +31.9 | 6.4 m | sharp | SE of the PSEP | [S: VP-MAP] |
| Large very subdued crater NW of the LM | ~(−20, −10) | ~15 m | very subdued | On the 1969 map; the TV stands near its north rim | [S: PSR-MAP], [E: position] |
| Fresh sharp-rimmed crater on the NW horizon | ~(−40, −57) | ~5 m | sharp | ~70 m from the LM "on a continuation of the line from the US flag to the TV camera" | [S: ALSJ-IMG 5855], [S: VP-PHOTOGRAM], [E: size and exact position] |
| C62 | ~(+48, −15) | 13 m | | 50 m from the LM, 18 m NW of Little West | [S: VP-PHOTOGRAM], [E: position] |
| Shallow depression south of the PSEP | centre ~(0, +80) | ~100 m | very shallow | | [S: VP-PHOTOGRAM], [E: position] |
| C7 | ~(−270, +270) | 140 m | | Nearest rim ~310 m SW | [S: VP-PHOTOGRAM], [C: centre = rim distance + radius at bearing 225°] |
| C5 | probably west, near rim ~200 m | ~200 m | fresh-rim height ~7 m, eroded | Probably the "hills" Armstrong saw out the windows, which the ALSJ places about 200 m from the LM | [S: VP-PHOTOGRAM], [S: ALSJ-POST], [E: direction] |
| **West Crater** | **~(+527, +126)**, i.e. bearing ~103°, ~540 m (±40 m) | 180 m (PSR) / 165 m (ALSJ) | 30 m deep | Sharp-rimmed, blocky ray crater. "The LM landed approximately 400 m west of" it (to the rim). Blocky ejecta apron extends ~250 m beyond the rim crest; blocks up to 5 m on the rim and inside. Rays of 1–2 m blocks extend past the landing site; one ray of coarse blocks lies north of the LM (AS11-37-5468). From the south rim of Little West, West's north rim lies 460 m away at azimuth 92.7°. | [S: PSR], [S: ALSJ-LAND], [S: ALSJ-IMG 5936], [C: centre] |
| Cat's Paw | ~6 km, on the western horizon | ~2 km | rim height ~70 m | Makes the low hills on the western skyline | [S: VP-PHOTOGRAM], [E: direction] |

### 3.7 Horizon

- The horizon is a gently undulating line about 2.4 km away. **[C]**
- Western skyline: hills about 0.6° high, extending ~19° along the horizon. These are rim segments of large craters several km away (a 60 m rim at 6 km appears 0.53° high after the ~3.7 m curvature drop). **[S: VP-PHOTOGRAM], [C]**
- Local ridges and crater rims 6–9 m high ("20, 30 feet") break the near horizon at 100–200 m. **[S: ALSJ-POST]**
- To the east, the rim of West Crater shows faintly on the horizon at azimuths ~92–112°, partly in shadow. **[S: ALSJ-IMG 5936]**
- To the north, rims of a distinctive cluster of craters just outside the landing ellipse show as flat domes. **[S: ALSJ-IMG 5885, 5954]**
- Rule of thumb: nothing on the horizon rises more than ~1° above the mathematical horizon. **[E]**

---

## 4. The descent stage as left

### 4.1 Overall geometry

| Item | Value | Tag |
|---|---|---|
| Height, footpad bottom to top of descent stage (gear extended) | 10 ft 7 in = **3.23 m** | [S: LMNEWS], [S: PRESSKIT] |
| Height of the top deck above the ground | ≈**3.15–3.2 m** (3.23 m minus 25–75 mm pad penetration and 0–25 mm stroke) | [C] |
| Structure | Two pairs of parallel beams in a cruciform, with an upper and lower deck **65 in (1.65 m)** apart. Beam ends **81 in (2.06 m)** from the centre. Five equal compartments (centre: engine; four arms: tanks). Struts between beam ends make four triangular bays (quads), giving an **irregular octagon** in plan. | [S: LMNEWS] |
| Octagon, faces on the ±Y and ±Z axes | Width ≈54 in = **1.37 m**, at 2.06 m from the centre | [C: five equal compartments across 162 in → 54 in each] [E: ±0.15 m] |
| Octagon, diagonal (quad) faces | Width ≈76 in = **1.94 m**, at 1.94 m from the centre | [C: from corners at (27, 81) in] [E: ±0.15 m] |
| Across the corners | ≈4.34 m. Published "diameter": 14 ft 1 in (4.29 m) in the press kit, 13 ft 10 in (4.22 m) in the Grumman quick-reference. | [C], [S: PRESSKIT], [S: LMNEWS] |
| Body vertical extent | Lower deck ≈1.55 m, upper deck ≈3.2 m above the ground | [C: 3.2 − 1.65] |
| Diagonal across the extended gear | 31 ft (9.45 m), taken as across the outer edges of opposite footpads | [S: LMNEWS] |
| **Footpad centres** | On a circle of radius **4.25 m**: +Z (−4.14, +0.98), −Z (+4.14, −0.98), +Y (−0.98, −4.14), −Y (+0.98, +4.14) | [C: (9.45 − 0.94)/2 = 4.25 m]. My measurement of the pads on the VP map gives 4.26 m. [S: VP-MAP] |
| Weight on each pad | ≈670 lb in lunar gravity (300 kg-mass equivalent); LM ≈16,000 lb at landing | [S: ALSJ-IMG 5926] |
| Quad numbering | Quads I–IV run counter-clockwise seen from above, starting left of the forward compartment: **I = +Z/−Y (SW, bearing 212°), II = −Y/−Z (SE, 122°), III = −Z/+Y (NE, 32°), IV = +Y/+Z (NW, 302°)** | [S: LMNEWS], [S: LM5S], [C: bearings] |
| Quad contents (LM-5) | I: S-band erectable antenna (not deployed on Apollo 11; still there). II: scientific equipment bay with the EASEP ("left rear quadrant ... looking forward"). III: no crew equipment. IV: MESA. | [S: LM5S], [S: PRESSKIT], [S: CAT] |
| Quad face centres (on the diagonal faces) | I (−1.02, +1.65); II (+1.65, +1.02); III (+1.02, −1.65); IV (−1.65, −1.02) | [C] |

### 4.2 Landing gear

| Item | Value | Tag |
|---|---|---|
| Layout | Four cantilever legs on the ±Y, ±Z axes. Each: a primary strut from the outboard end of a four-legged outrigger truss to the footpad, two secondary struts from the primary strut to a deployment truss on the lower structure. | [S: LMNEWS] |
| Primary strut | Piston-cylinder with crushable aluminium honeycomb; maximum stroke 32 in. On Apollo 11 it stroked 0–1 in. | [S: LMNEWS], [S: PSR] |
| Primary strut geometry | From the outrigger end at about r = 2.4 m, y = 2.9 m down to the pad ball joint at r = 4.25 m, y ≈ 0.25 m: length ≈3.3 m, inclined ≈34° from vertical | [E: from AS11-40-5927 and the LM-5 top view; ±0.2 m] |
| Primary strut diameter (with blanket) | ≈0.13 m upper (outer cylinder), ≈0.10 m lower | [E: scaled against the 0.94 m pad in AS11-40-5927] |
| Secondary struts | Two per leg, attach to the primary strut about 1.1–1.3 m above the ground and run inboard almost horizontally (slightly rising) to the lower corners of the stage, forming a V in plan | [E: from AS11-40-5927; ±0.2 m] |
| Footpad | Aluminium honeycomb dish, **37 in (0.94 m) diameter**, on a ball joint | [S: LMNEWS], [S: PRESSKIT] |
| Footpad shape | Shallow dish with an upturned rim; rim ~0.15–0.2 m high; ball joint ~0.25 m above the ground | [E: from AS11-40-5920, 5926] |
| Lunar-surface sensing probes | 67 in (1.70 m) long, on the +Y, −Y and −Z pads. **None on the +Z (ladder) pad.** | [S: ALSJ-LAND], [S: LMNEWS] |
| State of the probes | Bent back at the pad and lying almost flat on the ground, trailing **north** from each pad (the pads moved south while the probe tips dug in). +Y probe "flat on the ground pointing north"; −Y probe bent, with its earlier gouge under the engine bell; the −Z probe tip shows in AS11-40-5913. The probes "dug only a short distance into the surface". | [S: ALSJ-IMG 5858, 5865, 5913, 5921], [S: PSR] |
| Probe rod | Thin rod ~2–3 cm diameter with a small head | [E] |

### 4.3 Ladder, porch, plaque

| Item | Value | Tag |
|---|---|---|
| Ladder | On the primary strut of the forward (+Z) leg. **Nine rungs, 9 in (0.229 m) apart**, between two rails **20 in (0.51 m)** apart (centres). Top of ladder ~18 in below the forward end of the porch; bottom ~30 in above the footpad. | [S: LMNEWS] |
| First rung height above the pad | "About 3 ft or maybe 3½ ft" (0.9–1.07 m) because the strut hardly stroked | [S: PSR] |
| Rung heights above the ground | ≈1.0, 1.23, 1.46, 1.69, 1.91, 2.14, 2.37, 2.60, 2.83 m (±0.1) | [C: first rung 1.0 m + n × 0.229] |
| Ladder slope | Follows the strut, ≈30–34° from vertical | [E] |
| Porch (platform) | **32 in × 45 in (0.81 × 1.14 m)**, corrugated top, over the forward outrigger just below the (now gone) hatch, at about deck height (~3.1 m). It stays with the descent stage. | [S: LMNEWS], [C: height] |
| Porch centre | ≈(−2.53, 3.1, +0.60) (2.6 m out along +Z) | [C], [E: ±0.2 m] |
| Porch handrails | Tubular rails along both sides of the porch | [S: ALSJ-IMG 5863, 5866], [E: whether they belong to the descent stage; I believe they do] |
| **Plaque** | Stainless steel, **9 × 7⅝ in (229 × 194 mm), 1/16 in (1.6 mm) thick**, rolled to the curve of the ladder strut, held by four stainless straps, on the +Z primary strut behind the ladder rungs, between the third and fourth rungs. A thinner stainless cover protected it in flight; Armstrong removed it. | [S: PLAQUE] |
| Plaque content | Two hemispheres of Earth; "HERE MEN FROM THE PLANET EARTH / FIRST SET FOOT UPON THE MOON / JULY 1969, A.D. / WE CAME IN PEACE FOR ALL MANKIND"; signatures of Armstrong, Collins, Aldrin and Nixon | [S: PRESSKIT] |
| Plaque height | ≈1.3–1.6 m above the ground, facing outward (bearing 256.7°) | [E: from AS11-40-5897–5900, taken from over the +Z footpad; and "between the third and fourth rungs"] |
| Flag stowage | The flag was stowed in a long, thin thermal shroud under the left-hand ladder rail (seen from the front). The empty bracket remains. | [S: ALSJ-IMG 5862, 5868, 5900], [S: FLAG-PLATOFF] |

### 4.4 Descent engine

| Item | Value | Tag |
|---|---|---|
| Nozzle exit diameter | 59.0 in (**1.50 m**) for Apollo 14 and earlier | [S: DPS-WIKI] |
| Engine length | 85.0 in (2.16 m) in the infobox; the same page also gives 90.5 in (2.30 m) | [S: DPS-WIKI] |
| Nozzle extension | Radiation-cooled columbium (niobium) with an aluminide coating, crushable (can collapse 28 in on impact) | [S: LMNEWS-MP] |
| Appearance | Dark charcoal grey to black, matte to satin (AS11-40-5866, 5872, 5892) | [E: from photographs] |
| Clearance above the ground | **18–20 in (0.46–0.51 m)** from shadow measurements; "about 1 ft" by eye | [S: PSR] |
| Visible bell below the base heat shield | ≈1.0–1.1 m (from the lower deck at ~1.55 m to the exit at ~0.48 m) | [C], [E] |
| Base heat shield | Titanium shield under the stage; on the nozzle side a blanket of nickel foil and glass wool with an outer layer of H-film (Kapton); a 25-layer H-film bellows joins the nozzle to the shield | [S: LMNEWS] |
| Landing radar | Its antenna housing is under the stage, behind a heat shield, near the −Z/quad II side | [S: ALSJ-IMG 5927] |

### 4.5 MESA (quad IV)

| Item | Value | Tag |
|---|---|---|
| Position | Quad IV, between the +Z (ladder) and +Y legs, i.e. **to the left of the ladder seen from the front**, on the NW side. Face centre ≈(−1.65, −1.02). | [S: PRESSKIT], [S: LM5S] |
| How it works | Hinged at its lower edge; Armstrong pulled a lanyard on the porch and it swung down and out, tilted. Its thermal blankets were then pulled off. It served as a work table for the rock boxes. | [S: PRESSKIT], [S: LM5S], [S: ALSJ-IMG 5871, 5886] |
| Deployed table position | Work surface ≈2.5 m from the centre on bearing ~302°, about 1.0–1.2 m above the ground (Armstrong worked at it standing, AS11-40-5886) | [E: ±0.3 m] |
| Size | Pallet about 1.3–1.5 m tall (when stowed), 0.8–1.0 m wide, 0.5 m deep | [E: no drawing dimensions found; from photographs] |
| What remains on it | The TV wide-angle lens (the day lens was on the camera), the empty tripod stowage, the S-band antenna cable bag, tools (scoop, extension handle, tongs, hammer, gnomon) unless left on the ground, packing material. Everything except the two rock boxes, the SWC foil and the close-up camera film stayed on the Moon. | [S: LM5S stowage list], [S: CAT] |
| Look | Bright aluminium frame and trays, white and silver items, shreds of aluminised Mylar blanket; mostly in shadow (it faces NW, away from the morning Sun) | [S: ALSJ-IMG 5873, 5915], [E] |

### 4.6 Thermal blankets and colours, face by face

The descent stage is wrapped in multilayer blankets of aluminised Mylar and H-film (Kapton), at least 25 layers, crinkled by hand. Areas exposed to engine exhaust have an outer sandwich of nickel foil and Inconel mesh. **[S: LMNEWS]** The colours below come from the photographs, not from a drawing. **[E: from AS11-40-5866, 5927, 5961 and the frames listed]**

| Face / part | What it looks like | Best photographs |
|---|---|---|
| **+Z face** (forward, WSW, ladder) | Deep copper-orange crinkled foil (aluminised Kapton seen through the amber film), large glossy facets. The ladder and porch in front. This face is in the LM's own shadow all morning. | 5862, 5863, 5866–5869, 5895–5900, 5859–5861 |
| **Quad I** (SW, between ladder and −Y) | Upper part a flat **black** panel carrying a white placard with black capitals **"UNITED STATES"** in two lines (UNITED / STATES) with a thin gold border; copper foil below and wrapping round from the +Z face. The S-band antenna (stowed) sits behind a sheet of 5-mil aluminised Kapton with a small handle. | 5866 (right edge), 5864, 5887, 5888 |
| **−Y face** (SSE) | Copper/amber crinkled foil | 5892, 5893, 5850, 5865 |
| **Quad II** (SE, SEQ bay) | The bay: two compartments framed in gold-yellow Kapton, silver/aluminium structure inside; a black panel above. After deployment the doors were closed: a vertically hinged door on the left and a horizontally hinged door above. A pulley tape hangs over the −Z strut support. | 5927–5929, 5931, 5942, 5947, 5961, 5962 |
| **−Z face** (ENE) | Copper/amber crinkled foil; the landing-radar heat shield below | 5913, 5914, 5923–5926 |
| **Quad III** (NE) | Copper/amber foil, black panel above | 5914, 5922 |
| **+Y face** (NNW) | Copper/amber foil | 5917–5920, 5902 |
| **Quad IV** (NW, MESA) | Open MESA: aluminium frame and white/silver equipment; blanket shreds | 5866, 5886, 5894, 5901–5903, 5915 |
| Top-deck edges | Black blankets draped over the upper edges and corners | 5927, 5866 |
| **RCS plume deflectors** | **Apollo 11 had them.** Four deflectors, truss-mounted to the descent stage, under the downward-firing thrusters of the four RCS clusters, i.e. at the four diagonal corners of the top deck. They stay with the descent stage. Wrinkled foil surface. Size about 0.6 × 0.8 m each. | 5862, 5863 ("the plume deflector on the downward thruster on Buzz's side"), 5922 ("wrinkled surface of the RCS plume deflector"); [S: LMNEWS] for the mounting; [E: size] |
| Primary struts | Gold-yellow Kapton wrapping with silver bands in a segmented / spiral pattern | 5927, 5903 (gold strut foreground), 5919 |
| Secondary struts | Dark, near black | 5927 |
| Footpads | Gold-yellow foil on top; a different material on the engine-facing surfaces | 5925 ("note the difference in materials used to cover the footpad on the engine-facing surfaces"), 5926, 5920 |
| Engine bell | Dark charcoal | 5866, 5872, 5892 |
| US flag decal | No flag decal is visible on the descent stage in the photographs I checked; the flags in the photos are on the suits and PLSSs. Treat a descent-stage flag decal as unconfirmed. | [E] |

Suggested linear-RGB base colours (albedo; all foils very specular with a crinkle normal map):

| Material | Linear RGB | Roughness | Tag |
|---|---|---|---|
| Copper/amber Kapton over aluminium (main body) | (0.55, 0.22, 0.07) | 0.15–0.3, metallic | [E] |
| Gold-yellow Kapton (struts, pads, bay frame) | (0.75, 0.52, 0.15) | 0.2, metallic | [E] |
| Aluminised Mylar / bare aluminium | (0.85, 0.85, 0.87) | 0.1–0.3, metallic | [E] |
| Black panels | (0.03, 0.03, 0.03) | 0.6 | [E] |
| White placard | (0.8, 0.8, 0.78) | 0.7 | [E] |
| Engine bell | (0.06, 0.06, 0.065) | 0.5 | [E] |

### 4.7 The top deck after lift-off

| Item | Value | Tag |
|---|---|---|
| What was there | A Teflon-coated titanium blast deflector over the engine compartment, under the thermal blanket; H-film layers on it act as an ablative membrane against the ascent-engine exhaust deflected outward between the stages | [S: LMNEWS] |
| At lift-off | Aldrin, at 124:22:02: "Look at that stuff (insulation from the descent stage) go all over the place." | [S: ALSJ-LAUNCH] |
| From orbit today | The deck is "highly reflective ... more than five times brighter than the mare" (LROC at 2° incidence). So the deck surface is bright: exposed aluminised foil, the blast shield, scorched H-film. | [S: LROC-65] |
| Visible items | Four interstage fittings (two on the forward beams, two on the aft beams of the side compartments), cut umbilical stubs, the porch | [S: LMNEWS], [E: what is visible] |
| Modelling advice | A flat octagonal deck at y ≈ 3.2 m, mostly bright silver-gold with darker scorch patches round the centre, torn and lifted blanket edges, some missing blanket panels exposing aluminium skin | [E] |

---

## 5. Everything else on the surface

Positions are in the frame above. "VP map" = Pietrobon 2012 photogrammetric map (the most recent survey). The 1969 PSR map puts several items closer to the LM; the photogrammetry page lists the shifts. **[S: VP-PHOTOGRAM]**

### 5.1 US flag

| Item | Value | Tag |
|---|---|---|
| Pole base | **(−8.3, −6.8)**: 10.7 m from the LM centre (±0.2 m), 7.8 m from the +Y pad, bearing ≈310° | [S: VP-PHOTOGRAM], [S: VP-MAP], [C] |
| Ground | Placed on ground already trampled between the MESA and the TV | [S: FLAG-COND] |
| Staff | Two-part telescoping aluminium tube, about 1 in (25 mm) diameter, 1/32 in wall, anodised gold, hardened steel point; total length 235 cm (±2) | [S: FLAG-PLATOFF], [S: VP-PHOTOGRAM] |
| Height of the staff top above ground | 2.17 m (about 18 cm in the ground; the crew reported 6–9 in) | [S: VP-PHOTOGRAM], [S: FLAG-PLATOFF] |
| Red ring | Painted 18 in (0.46 m) from the bottom of the pole (below ground here) | [S: FLAG-PLATOFF] |
| Tilt | ≈2° toward the west | [S: VP-PHOTOGRAM] |
| Crossbar | Hinged, telescoping, at the staff top. On Apollo 11 it was not fully extended: photogrammetric length 1.18 m, about 40 cm short. Hence the permanent "ripple". | [S: FLAG-PLATOFF], [S: VP-PHOTOGRAM] |
| Crossbar direction | Points about 24° south of east from the staff (bearing ≈114°) | [S: VP-PHOTOGRAM] |
| Fabric | Nylon, 3 × 5 ft (0.91 × 1.52 m) nominal; hem along the top over the crossbar, a loop at the bottom to the staff. Photogrammetric width (height of the cloth) 83 cm. | [S: FLAG-PLATOFF], [S: VP-PHOTOGRAM] |
| Fabric shape as left | Hanging from a 1.18 m bar, so the 1.52 m cloth bunches into 3–4 vertical ripples, top edge at ~2.1 m, lower edge at ~1.3 m | [C], [E] |
| Later | After the PLSS jettison Armstrong noticed the flag's orientation had changed; in a later 16-mm frame it points north. Aldrin at lift-off: "I looked up long enough to see the flag fall over." | [S: ALSJ-LAUNCH], [S: FLAG-COND] |
| Today | Lying on the ground, almost certainly bleached white and brittle (see section 7) | [S: FLAG-COND] |

### 5.2 TV camera and cable

| Item | Value | Tag |
|---|---|---|
| Position (tripod) | **(−15.6, −19.0)**: 24.5 m from the LM centre at bearing 321° (VP map). The 1969 map has it at (−11.7, −16.3); the 1978 and later maps put it ~2.5 m farther west and north. The ALSJ text says "about 18 meters (60 feet) from the MESA" and "about 20 meters northwest of the LM". | [S: VP-MAP], [S: PSR-MAP], [S: VP-PHOTOGRAM], [S: ALSJ-STEP] |
| Pointing | At the LM (bearing ~140° from the camera), with the day lens | [S: ALSJ-STEP], [C] |
| Camera | Westinghouse black-and-white slow-scan camera, 10 fps, 320 lines; body **10.6 × 6.5 × 3.4 in (269 × 165 × 86 mm)**, 7.25 lb | [S: PRESSKIT] |
| Camera finish | Light grey / silver-white body with a lens and lens hood | [E] |
| Tripod | 1.74 lb; camera at about 1.3–1.5 m above ground | [S: LM5S], [E: height] |
| Cable | **100 ft (30.5 m)**, 2.4 lb, from the MESA to the camera. Direct distance MESA–TV is ~18–22 m, so ~8–12 m of slack lies in loose loops. The cable kept a spiral set from storage and stuck up "3 or 4 inches" from the ground; "foot-grabbing loops" show in AS11-40-5874/75. | [S: LM5S], [S: ALSJ-MOB], [S: ALSJ-IMG], [C] |
| Cable route | From the MESA (−2.1, −1.3) NW past the flag's north-east side to the tripod; scratch marks parallel to it | [S: ALSJ-IMG 5872, 5873, 5905], [S: PSR-MAP] |
| Cable look | Thin (≈1 cm) light-coloured cable | [E] |
| Lenses | The wide-angle lens (used for the first step) was swapped for the day lens; "We never used that (lens) again." | [S: ALSJ-STEP] |

### 5.3 Solar Wind Composition (SWC) staff

| Item | Value | Tag |
|---|---|---|
| Position | **(−3.9, −7.1)**, NNW of the LM, 8 m from the centre; after removing the foil Aldrin moved the pole "about three feet left" and re-planted it, where it stayed upright | [S: VP-MAP], [S: ALSJ-CLS] |
| Pole | ≈1.48–1.5 m above ground; thin aluminium telescoping staff with a crossbar | [S: VP-PHOTOGRAM] |
| Foil | Aluminium, 4000 cm² (photogrammetry 1.325 × 0.29 m), exposed 77 minutes, rolled up and **returned to Earth**. The bare staff (with its small foil roller housing at the top) stays. | [S: PSR], [S: VP-PHOTOGRAM] |

### 5.4 EASEP: Passive Seismic Experiment Package (PSEP)

| Item | Value | Tag |
|---|---|---|
| Position | **(−0.2, +28.5)**, south of the LM; "about 80 feet (24 meters)" from the −Y footpad | [S: VP-MAP], [S: ALSJ-CLS] |
| Orientation | Placed on an east–west axis: the two solar panels stick out **east and west** of the central package, their long dimension running **north–south**. Aligned with the shadow of a gnomon on top of the seismometer (Aldrin set the shadow to the 45° mark). Levelled "by eyeball"; the BB ended "right in the middle". | [S: EASEP-BG], [S: PSEP-NASM], [S: ALSJ-CLS] |
| Pallet | ≈26.25 × 24.0 in (0.667 × 0.610 m), 9.0 in (0.229 m) high | [S: PSEP-NASM] |
| Seismometer canister | Cylinder 11.0 in (0.279 m) diameter, 9.0 in (0.229 m) high per the NASM measurement (the 1969 brochure says 15 in high), beryllium with a highly reflective thermal cover; the BB level and the three-pronged "cricket wicket" gnomon on top | [S: PSEP-NASM], [S: EASEP-BG], [S: ALSJ-IMG 5947] |
| Solar panels | Two panels, each **73.25 × 13.0 in (1.860 × 0.330 m)**, 0.5 in (13 mm) thick, each made of three 23.75 × 13 in segments of 5.5 × 0.75 in cells. Tilted down outward: top edges 60.0 in (1.524 m) apart, bottom edges 69.0 in (1.75 m) apart, bottom clearance 2.5 in (64 mm). Tilt ≈20° from vertical by NASM, ≈30° by photogrammetry on the Moon. Output 33–43 W. | [S: PSEP-NASM], [S: VP-PHOTOGRAM], [S: EASEP-BG] |
| Panel colour | Dark blue-black cells, aluminium frames, back faces white/silver | [E] |
| Antenna | Helical: ribbon wound on a fibreglass cylinder **23 in long × 1.5 in diameter (0.58 m × 38 mm)**, on a mast, aimed at Earth (west, ~59° up); "baton-like". | [S: EASEP-BG], [S: ALSJ-IMG 5947] |
| Other | Two isotope heaters (3 × 3 in, 15 W each), a dust detector 1¾ × 1¾ × 2⅔ in, carrying handle, deployment handle; release pins and small hardware discarded on the ground 1–2 m from the package | [S: EASEP-BG], [S: PRESSKIT], [S: ALSJ-IMG 5947] |
| Weight | 100 lb on Earth; 18.7 lb in lunar gravity | [S: PRESSKIT], [S: PSR] |
| Bounding box as deployed | ≈1.8 (E–W) × 1.86 (N–S) × ~1.0 m high (antenna top) | [C], [E: antenna height] |
| Around it | A dark trampled halo visible from orbit, from the long levelling effort; soil pushed aside on its south side | [S: LROC-65], [S: ALSJ-IMG 5946] |
| Status | Returned seismic data for three weeks; no longer operating | [S: LROC-484] |

### 5.5 EASEP: Laser Ranging Retro-Reflector (LRRR)

| Item | Value | Tag |
|---|---|---|
| Position | **(−1.8, +21.5)** (±0.8 m in x): VP map (−2.4, +21.5); NASA catalogue coordinates give (−1.2, +21.5). "60 feet (18 meters)" from the centre of the −Y footpad. | [S: VP-MAP], [S: CAT], [S: ALSJ-CLS], [C: catalogue lat/lon difference × 30.32 m per 0.001°] |
| Array | 100 fused-silica corner cubes, 3.8 cm diameter, in a 10 × 10 grid, recessed in cylindrical cavities in an aluminium panel ~46 cm square (photogrammetry 0.44–0.45 m) | [S: ILRS-A11], [S: EASEP-BG], [S: VP-PHOTOGRAM] |
| Aim | The array is tilted on an aim-angle bracket toward the Earth's mean direction: ~23.5° from horizontal, face toward the west (rising toward the east). Aligned east–west with a bubble level; "the bubble is level and the alignment appears to be good". | [S: EASEP-BG], [S: ALSJ-CLS], [C: the angle between the site and the sub-Earth point (0°, 0°) is 23.5°] |
| Pallet | Bearing area 708.5 in² (≈0.68 × 0.68 m); weight 65 lb on Earth, 8.7 lb in lunar gravity | [S: PSR], [S: EASEP-BG] |
| Look | Silver aluminium panel with a 10 × 10 grid of round dark "eyes" (the cubes look black except along the retro direction), on a low folding support | [E] |
| Debris next to it | **LRRR cover** at (+1.15, +23.05) (a flat square, white/silver); **LRRR fitting ("hockey stick")** at (−1.15, +21.8) | [S: VP-MAP], [S: ALSJ-IMG 5952] |
| Status | Still in use for lunar laser ranging; efficiency down by a factor of ~10 (more near full Moon), probably dust or abrasion on the cube faces | [S: ALSJ-IMG 5952], [S: MURPHY2010] |

### 5.6 Cameras

| Item | Where | Notes | Tag |
|---|---|---|---|
| **Hasselblad 500EL Data Camera** (EVA camera) | Left on the surface near the MESA / ladder, exact spot undocumented; estimate ≈(−3, −1) ±2 m | Silver finish, 60 mm Biogon, réseau plate. The magazine was removed and sent up on the LEC. "The EVA Hasselblad was purposefully left outside." | [S: ALSJ-PEVA], [S: CAMS], [S: HASS-SITE], [S: NASA-PHOTO], [E: position] |
| Hasselblad 500EL (IVA camera, black, 80 mm Planar) | Jettisoned from the cabin after the EVA with the trash; near the foot of the ladder | "before we proceeded to jettison the camera" | [S: ALSJ-PEVA], [S: HASS-SITE] |
| **Apollo Lunar Surface Close-up Camera (ALSCC, "Gold camera")** | Body left near the ladder / MESA (Aldrin removed its film cassette "in the LM shadow, near the ladder"); estimate ≈(−4, −0.5) ±2 m | Box camera on a long handle used like a walking stick; area photographed 72 × 82.8 mm, f/22.6. Earlier stations: (+10.9, +4.4); on a flat rock at (+0.65, +20.2) during the EASEP deployment; carried to Little West. | [S: ALSJ-CLS], [S: NSSDC70-06], [S: VP-MAP], [S: LM5S] |
| Polarising filter (Hasselblad) | Not located | Listed as left | [S: CAT] |

### 5.7 Items jettisoned from the cabin and thrown down

Jettison came at about GET 114:14 (21 July 07:46 UTC), after repressurisation; "Both PLSSs could be seen on the TV as they tumbled out of the hatch", and each "bounced once on the porch". The seismometer recorded the impacts. **[S: ALSJ-PEVA]**

| Item | Quantity | Likely position | Size / look | Tag |
|---|---|---|---|---|
| PLSS backpacks (with remote control units) | 2 | Within ~1–4 m of the +Z footpad, below the porch, e.g. (−5.5, +0.5) and (−6.5, +2.0) | ≈0.66 × 0.46 × 0.25 m each, white Beta-cloth covered | [S: CAT], [S: ALSJ-PEVA], [E: positions ±2 m, size] |
| Lunar overshoes | 2 pairs | Same area | White/blue, ~0.35 m long | [S: CAT], [E] |
| ECS LiOH canisters | 2 | Same area | Cylinders | [S: CAT], [S: ALSJ-PEVA] |
| Replacement LiOH canister container | 1 | Same area | | [S: ALSJ-PEVA] |
| Trash bag(s), food (4 man-days), urine and faecal collection assemblies, emesis bags, PLSS condensate container, filters, waist tethers, gas-connector covers, LEC and its bags | various | Same area; one small item stayed on the porch ("a small part of the left-hand-side storage container") | Mixed white/silver bags | [S: CAT], [S: ALSJ-PEVA], [S: ARTIFACTS] |
| Armrests | — | Not listed for Apollo 11 in the NASA catalogue; not mentioned in the post-EVA transcript. Treat as unverified. | | [S: CAT], [S: ALSJ-PEVA] |
| **Lunar Equipment Conveyor (LEC)** | 1 | Thrown down at the end of the EVA, near the ladder | Flat strap loop with hooks, dust-covered | [S: ALSJ-CLS], [S: CAT] |
| **Pre-EVA jettison bag** | 1 | Under the LM between the +Z and −Y struts: **(−1.0, +2.1)** ±1 m; "two anonymous pieces of trash" next to it (probably SRC padding) | White bag | [S: ALSJ-IMG 5850, 5887, 5892], [S: VP-MAP], [S: PSR-MAP] |
| Contingency sampler handle | 1 | Jettisoned near the ladder; its ring identified in AS11-40-5871 south of the ladder: ≈(−4.5, +1.5) | | [S: ALSJ-IMG 5864, 5871], [E: position] |
| Kapton cover of the SEQ-door tapes | 1 | Next to the −Z strut | 5-mil aluminised Kapton sheet with two small handles | [S: ALSJ-IMG 5927] |
| **Memorial packet**: Apollo 1 patch, Gagarin and Komarov medals, small gold olive branch; the NASA release also lists the silicon disc of goodwill messages | 1 small packet | Tossed down from the porch by Aldrin at GET 111:37:02; it "falls to Neil's right" at the foot of the ladder and he moves it with his foot: ≈(−5, +0.5) ±1.5 m | Small white cloth packet, ~10–15 cm | [S: ALSJ-CLS], [S: CAT], [E: position and size] |

### 5.8 Tools and sampling sites

| Item | Position | Notes | Tag |
|---|---|---|---|
| Large scoop, extension handle, tongs, hammer, gnomon (without mount) | Not documented; most likely at or under the MESA, the hammer possibly near the core-tube site | All listed as left. The gnomon was not used on Apollo 11. | [S: CAT], [S: ALSJ-CLS], [E: positions] |
| Core-tube sites | Two holes ~3 m apart ~6 m NW of the LM, next to the SWC (core 1 at ≈(−3.5, −6.5)) | Driven 15–20 cm with the hammer. The tubes were returned; one end cap was lost on the surface. | [S: PSR], [S: VP-MAP], [S: ALSJ-CLS] |
| Contingency sample area | In front of quad IV, near the ladder | Several partial scoops, 2–3 in deep | [S: PSR] |
| Bulk sample area | In front of quad IV and the +Y leg, 2–5 m from the MESA; furrows from scooping; one rock removed ~4 m from the +Z footpad at azimuth 250° | | [S: PSR], [S: ALSJ-IMG 5901, 5902] |
| Documented samples | 15–20 ft (5–6 m) north of the LM, then between the LM and Double Crater (SW) and between the LM and the EASEP (S) | ~20 rocks with tongs | [S: PSR], [S: ALSJ-CLS] |
| Bootprint soil experiment | ≈(−10.4, −3.3) | Fresh prints photographed in 5876–5880 | [S: VP-MAP], [S: ALSJ-IMG] |
| S-band erectable antenna | Still stowed in quad I | Never deployed on Apollo 11 | [S: LM5S], [S: CAT] |

### 5.9 Tracks: where the soil is trampled

From the PSR and Pietrobon maps, the LROC overlay, and Armstrong's photos. **[S: PSR-MAP], [S: VP-MAP], [S: VP-LROC-OVERLAY], [S: LROC-484], [S: ALSJ-IMG 5961]**

| Area | Shape | Notes |
|---|---|---|
| Core area round the LM | Irregular blob ~15 m (E–W) × 20 m (N–S), centred ~3 m NW of the LM centre; densest on the west and north (ladder, MESA, flag, SWC, bulk sample) | Almost every square decimetre printed. Under the LM itself only a few prints (Aldrin's inspection). |
| Path to the TV | Band ~2–3 m wide from the MESA NW to the tripod (24 m), plus the cable scratches | Armstrong carried the TV out walking sideways |
| Path to the EASEP | From the SEQ bay (SE side) south over crater γ's rim to the LRRR and PSEP; dense trampled patch ~6 × 8 m round the PSEP and LRRR | Dark halo round the PSEP visible from orbit |
| Armstrong's run to Little West | Single line of prints east from ~(+10, +5) past Pan 4 at (+17.0, +10.1) to Pan 5 on the WSW rim at (+56.1, +8.6); the return runs a little to the north (photo 5962 taken on the way back, ~(+34, +9)) | ~120 m round trip in about 3 min 15 s; ~1 m/s (3.6 km/h) |
| Short loops | Aldrin to Pan 2 on the NE rim of the younger Double Crater component (−15.1, +2.8); to Pan 3 north at (−1.5, −12.1); loops NE and E within ~15 m; Armstrong's Pan 1 at the ladder foot (−5.6, +0.9) and a step 3.9 m north for 5859–5861 | |
| Total | Combined distance walked 750–1000 m; the tracks "cover less area than a typical city block" | [S: PSR], [S: LROC-484] |

Gait and stride:

| Item | Value | Tag |
|---|---|---|
| Gait | Mostly flat-footed walking, one foot in front of the other; Armstrong loped to Little West | [S: ALSJ-GAITS] |
| Walking step length | 0.39 m ± 0.08 (15.4 ± 3.3 in), all Apollo crews pooled; speed 0.42 ± 0.16 m/s | [S: GAIT-PMC] |
| Loping step | ≈0.8–1.2 m | [E] |
| Print pattern | Pairs of prints ~0.15–0.25 m apart sideways; heel-drag scuffs between steps (AS11-40-5949) | [S: ALSJ-IMG 5949], [E: spacing] |

---

## 6. Photography reference

### 6.1 Camera

| Item | Value | Tag |
|---|---|---|
| Body | Hasselblad 500EL Data Camera: electric, silver finish, chest-mounted on the suit's RCU bracket, fired by a trigger on the handle | [S: HASS], [S: NSSDC70-06] |
| Lens | Zeiss Biogon 60 mm f/5.6 (only this lens on the surface); detachable polarising filter | [S: HASS] |
| Field of view | **49.2° on each side, 66° on the diagonal** (square) | [S: NSSDC70-06] |
| Image size on film | ≈55 × 55 mm (70 mm film) | [C: 2 · 60 · tan(24.6°) = 54.9 mm] |
| Focus range | 3 ft to infinity. Pre-set detents: 50 ft (15 m) for far field, 20 ft (6 m) for near field; the crew often set focus by eye instead. Effective focal length 63.50 / 61.93 / 61.27 mm at 5.3 / 15 / 74 ft focus. | [S: NSSDC70-06], [S: CAMS], [S: PSR], [S: VP-PHOTOGRAM] |
| Apertures and shutter | f/5.6–f/22; 1 s – 1/500 s | [S: NSSDC70-06] |
| Settings actually used | f/5.6 as the default; f/8 or f/11 for down-Sun views. "Generally ... the recommended exposure settings", sometimes interpolated or bracketed. | [S: ALSJ-STEP], [S: PSR] |
| Shutter | 1/250 s for most surface frames | [E: standard Apollo practice; not confirmed for Apollo 11] |
| Shadowed subjects | f/5.6 at 1/60–1/125 s | [E] |
| Film (magazine 40/S) | Kodak SO-168 Ektachrome EF, colour reversal, ASA 160 for surface photography; thin base, 160 colour frames per magazine | [S: NSSDC70-06], [S: HASS], [S: CAMS] |
| Exposure check | Sunlit regolith ≈124 klx × 0.08 / π ≈ 3200 cd/m² at moderate phase; at ISO 160 that is EV ≈ 14.6, i.e. f/8 at 1/250 s to f/11 at 1/250 s (one stop brighter down-Sun, darker up-Sun) | [C: EV = log2(L·S/12.5)] |
| Réseau | Glass plate at the film plane with crosses every **10 mm** (a 5 × 5 grid on the frame), arms 1 mm long and 0.02 mm wide, larger central cross. Black crosses on the slides. | [S: HASS] |
| Rendering notes | No lens flare from air; frames have a slight warm cast from the Ektachrome; the sky is pure black | [E] |

### 6.2 Named viewpoints

Camera height: chest bracket ≈1.3 m above the ground unless noted. **[E]** Positions are camera stations read from Pietrobon's map (station markers and arrows), with the photo check given. Bearings ±5°, positions ±1 m. **[S: VP-MAP], [S: ALSJ-IMG], [E]**

| Name | Frame | Camera (x, y, z) | Look bearing / pitch | What is in it |
|---|---|---|---|---|
| **Visor** | AS11-40-5903 | (−3.4, 1.3, −4.1) | 57° / −8° | Aldrin ~4 m away, just beyond the +Y strut, facing the camera; the Sun up and to the right (out of frame) so his shadow runs toward the lower left; the +Y footpad and probe in gold foil at the right edge; bootprints in the foreground. Armstrong, the LM and the flag are reflected in the visor. Taken 21 July ~04:14 UTC (Sun 14.7°). |
| **Flag salute** | AS11-40-5875 (5874) | (−9.6, 1.3, −14.3) | 169° / −5° | Aldrin facing up-Sun beside the flag (7.6 m away); the +Z leg of the LM at the left edge; the TV cable loops and sharp bootprints in the foreground; Double Crater beyond the LM shadow |
| **Bootprint** | AS11-40-5878 (5877) | (−10.4, 1.0, −3.3) | ~0° (north) / −65° | One fresh right-boot print on pristine soil, ~0.6–1 m from the lens; shadow inside the print on its right side; scattered pebbles |
| **Plaque** | AS11-40-5899 | (−4.1, 1.3, +1.0), over the +Z footpad | 76.7° / +5° | The plaque on the ladder strut behind the rungs, in the LM's shadow |
| **SEQ bay** | AS11-40-5927 | (+11.9, 1.3, +6.2) | 303° / 0° | Aldrin from behind at the open SEQ bay; the whole descent stage, −Y leg left, −Z leg right; the jettisoned Kapton cover beside the −Z strut |
| **EASEP with LM** | AS11-40-5948 / 5949 | (+1.6, 1.3, +34.8) / (−1.4, 1.3, +35.3) | 348° / 5° | PSEP with both panels out and Aldrin (5948); the split boulder gt11, the LRRR, the LM, the flag and the TV in the background (5949) |
| **LRRR close-up** | AS11-40-5952 | (−4.1, 1.3, +24.5) | 30° / −25° | The LRRR array, 3.2 m away; the close-up camera on a flat rock behind; the discarded "hockey stick" fitting |
| **LM from Little West** | AS11-40-5961 | (+56.1, ~2.5, +8.6) (rim above the LM's level) | 279° / −2° | Down-Sun view of the whole LM 57 m away; Armstrong's shadow and the close-up camera's shadow in front; dark tracks leading left to the EASEP and right to the TV; flag and SWC beside the LM |
| **Earth over the LM** | AS11-40-5924 | (+5, 1.3, −1), near the −Z pad | 273° / +45° | The gibbous Earth above the ascent stage (for a descent-stage-only scene, the deck edge) |
| **Neil at the MESA** | AS11-40-5886 | (−15.1, 1.3, +2.8), Pan 2 | 70° / 0° | The only good Hasselblad picture of Armstrong; flag and SWC on the left |

---

## 7. What a visitor today would see differently

Today means late 2026: about 57 years, ≈710 lunar day–night cycles, since July 1969. **[C]**

| Change | What to model | Tag |
|---|---|---|
| **Ascent stage gone** | Only the descent stage, ~3.2 m tall; the porch and ladder stay | [S: CAT] |
| **Flag down** | Aldrin "looked up long enough to see the flag fall over". No flag shadow in LROC images (the flags at Apollo 12, 16 and 17 do cast shadows). Model it lying on the ground near (−8.3, −6.8), probably toward the north-west, away from the LM. | [S: FLAG-COND], [E: fall direction] |
| **Flag fabric** | Nylon under 57 years of unfiltered UV: "probably ... bleached white", possibly brittle, tattered or disintegrating (expert opinion; nobody has looked). The anodised gold pole probably faded but intact. | [S: FLAG-COND] |
| **Insulation debris** | Ascent-engine blast scattered Kapton and Inconel debris; the press kit's deployment zones even mark a "possible contamination by Kapton and Inconel debris" zone round the LM. For scale, a blanket fragment from the Apollo 15 lift-off landed about 180 m away. Model a few dozen crumpled foil fragments (5–50 cm) within 10–30 m and a few out to ~100–150 m, more to the west and east (along the ascent path). | [S: ALSJ-LAUNCH], [S: PRESSKIT], [E: distribution; the Apollo 15 figure is from my earlier research notes and its source page was not re-checked] |
| **Top deck** | Bright, scorched, partly stripped of blanket; LROC sees it at >5× mare brightness | [S: LROC-65] |
| **Soil near the LM** | Lift-off blast swept the area round the LM again; some nearby bootprints may be softened within a few metres of the LM. Lightweight items (bags, foil) may have been blown away from the porch area. | [E] |
| **Tracks** | Still visible from orbit 40+ years later: dark paths round the LM, to the experiments and to Little West | [S: LROC-484], [S: LROC-65] |
| **Bootprints** | Practically unchanged at the centimetre scale. Micrometeorite gardening reworks the top ~2 cm over tens of thousands of years, so 57 years does almost nothing. | [E: based on published regolith-overturn rates (Speyerer et al. 2016, Nature 538, 215), not fetched] |
| **Blast zone** | Still brighter than the surroundings (the Chang'e-3 comparison shows such zones persist for decades) | [S: CLEGG], [S: LROC-929] |
| **Kapton and Mylar** | Thermal cycling (equatorial surface 95–390 K, i.e. about −180 °C to +120 °C) and UV: expect the amber films to darken toward brown, Mylar to embrittle and tear, loose blanket edges to curl. Bare metal (footpads, strut fittings, aluminium) unchanged. | [S: NSSDC-MOON] (temperatures), [E: material behaviour] |
| **Paints and white surfaces** | Surveyor 3, after 2.6 years, came back with its white surfaces darkened by lunar dust and radiation; LM-blown dust also sandblasted it. Expect white parts (PLSS covers, TV camera, LRRR cover, placard) to be tan-grey. | [S: SP284] |
| **LRRR** | Still working but with ~10× lower return than in the 1970s, consistent with a dust film or abrasion on the corner cubes | [S: MURPHY2010] |
| **PSEP** | Dead since 1969; panels and antenna in place | [S: LROC-484] |
| **Shadows from orbit** | LROC images show the descent stage as a bright spot with a long shadow at low Sun; the LRRR, its cover and the PSEP are resolvable at 0.25 m per pixel (M175124932R from 24 km) | [S: LROC-484], [S: VP-PHOTOGRAM] |
| **No change** | No wind, no water, no oxidation: positions of everything except the flag, light debris and things blown at lift-off are as in July 1969 | [E] |

---

## 8. Object table

Heading = bearing the object's front faces (or its long axis for linear objects). Sizes are width × depth × height in metres. x and z are in the frame defined at the top.

| Object | x | z | Heading | Bounding size (m) | Main materials and colours | Tag |
|---|---|---|---|---|---|---|
| Descent stage body (octagon) | 0.0 | 0.0 | +Z = 256.7° | 4.34 across corners; y 1.55–3.2 | Copper/amber and gold Kapton, black panels, aluminium | §4.1 |
| Descent engine bell | 0.0 | 0.0 | — | Ø 1.50 at exit, exit at y ≈ 0.48 | Dark columbium | §4.4 |
| Footpad +Z (ladder) | −4.14 | +0.98 | — | Ø 0.94 × 0.2 | Gold Kapton, aluminium | §4.2 |
| Footpad −Z | +4.14 | −0.98 | — | Ø 0.94 × 0.2 | same | §4.2 |
| Footpad +Y | −0.98 | −4.14 | — | Ø 0.94 × 0.2 | same | §4.2 |
| Footpad −Y | +0.98 | +4.14 | — | Ø 0.94 × 0.2 | same | §4.2 |
| Probes (+Y, −Y, −Z) | from each pad | | trailing ~north (≈350°) | 1.70 long, Ø 0.03, flat on the ground | Metal, bent | §4.2 |
| Ladder | −3.1 (centre) | +0.74 | 256.7° | 0.51 wide, rungs y 1.0–2.83 | Aluminium | §4.3 |
| Porch | −2.53 | +0.60 | 256.7° | 0.81 × 1.14 at y ≈ 3.1 | Aluminium, corrugated | §4.3 |
| Plaque | ≈−3.6 | ≈+0.85 | 256.7° | 0.229 × 0.194, y ≈ 1.3–1.6 | Stainless steel, curved | §4.3 |
| MESA (deployed) | −2.1 | −1.3 | 301.7° | ~0.9 × 0.5 × 1.4, table y ≈ 1.1 | Aluminium, white/silver equipment | §4.5 |
| RCS plume deflectors (4) | at r ≈ 2.2, bearings 32°, 122°, 212°, 302° | | outward | ~0.6 × 0.8 each, y ≈ 3.2 | Wrinkled foil | §4.6 |
| "UNITED STATES" placard | ≈−1.0 | ≈+1.65 | 211.7° | ~0.5 × 0.25, y ≈ 2.7 | White, black letters, on black panel | §4.6, [E] |
| Flag (fallen) | −8.3 | −6.8 | lying | pole 2.35 × Ø 0.025, cloth 0.91 × 1.52 | Nylon (bleached), gold-anodised Al | §5.1 |
| Flag (as in July 1969) | −8.3 | −6.8 | crossbar 114° | 1.18 × 0.03 × 2.17 | Nylon red/white/blue, gold Al | §5.1 |
| SWC staff | −3.9 | −7.1 | — | Ø 0.02 × 1.5 | Aluminium | §5.3 |
| TV camera on tripod | −15.6 | −19.0 | ~140° (at the LM) | 0.27 × 0.17 × 0.09 on a ~1.4 m tripod | Grey/silver body, black lens | §5.2 |
| TV cable | MESA → TV | | ~321° | 30.5 m long, Ø ~0.01, loops 3–4 in high | Light grey | §5.2 |
| PSEP | −0.2 | +28.5 | panels E–W (axis 90°) | 1.80 × 1.86 × ~1.0 | Beryllium can (reflective), dark solar cells, white pallet | §5.4 |
| LRRR | −1.8 | +21.5 | face west, tilted ~23.5° | 0.68 × 0.68 × ~0.3 | Aluminium, fused silica | §5.5 |
| LRRR cover | +1.15 | +23.05 | — | ~0.5 × 0.5 × 0.02 | White/silver | §5.5, [E: size] |
| LRRR fitting ("hockey stick") | −1.15 | +21.8 | — | ~0.5 long | Metal | §5.5, [E: size] |
| Hasselblad Data Camera | ≈−3 | ≈−1 | — | 0.2 × 0.2 × 0.15 | Silver | §5.6, [E] |
| Hasselblad IVA camera | ≈−5.5 | ≈+1 | — | 0.2 × 0.2 × 0.15 | Black | §5.6, [E] |
| ALSCC close-up camera | ≈−4 | ≈−0.5 | — | ~0.25 box on a ~0.9 m handle | Gold/silver | §5.6, [E] |
| PLSS ×2 | ≈−5.5, −6.5 | ≈+0.5, +2.0 | random | 0.46 × 0.25 × 0.66 each | White fabric covers | §5.7, [E] |
| Overshoes ×2 pairs, LiOH ×2, bags, LEC, trash | around (−5.5, +1) ±2 m | | random | small | White, silver | §5.7, [E] |
| Pre-EVA jettison bag | −1.0 | +2.1 | — | ~0.4 × 0.3 × 0.2 | White | §5.7 |
| Memorial packet | ≈−5 | ≈+0.5 | — | ~0.15 × 0.1 × 0.03 | White cloth | §5.7, [E] |
| Kapton tape cover | ≈+4.0 | ≈−0.6 | — | ~0.3 × 0.2 sheet | Amber/silver | §5.7, [E: position] |
| Contingency sampler handle | ≈−4.5 | ≈+1.5 | — | ~1 m rod with ring | Aluminium | §5.7, [E] |
| Scoop, extension handle, tongs, hammer, gnomon | around the MESA | | — | ~0.3–1 m long each | Aluminium, steel | §5.8, [E] |
| Little West crater | +68 | −2 | — | Ø 33, depth 4 | Regolith, blocks on floor | §3.6 |
| Double Crater (W, younger) | −19.3 | +9.6 | — | Ø 12–14, depth ~1 | Regolith | §3.6 |
| Double Crater (E, older) | −7.4 | +12.9 | — | Ø 10–13, depth ~1 | Regolith | §3.6 |
| West Crater | ~+527 | ~+126 | — | Ø 165–180, depth 30 | Blocky rim, blocks to 5 m | §3.6 |

---

## 9. Sources

| Key | Source | URL |
|---|---|---|
| ALSJ-A11 | Apollo Lunar Surface Journal, Apollo 11 index (E. Jones, K. Glover) | https://apollojournals.org/alsj/a11/a11.html |
| ALSJ-LAND | ALSJ, "The First Lunar Landing" | https://apollojournals.org/alsj/a11/a11.landing.html |
| ALSJ-POST | ALSJ, "Post-landing Activities" (attitude, coordinates, Sun, window view) | https://apollojournals.org/alsj/a11/a11.postland.html |
| ALSJ-STEP | ALSJ, "One Small Step" (TV placement, f-stops) | https://apollojournals.org/alsj/a11/a11.step.html |
| ALSJ-MOB | ALSJ, "Mobility and Photography" (TV cable) | https://apollojournals.org/alsj/a11/a11.mobility.html |
| ALSJ-CLS | ALSJ, "EASEP Deployment and Closeout" | https://apollojournals.org/alsj/a11/a11.clsout.html |
| ALSJ-PEVA | ALSJ, "Trying to Rest" (jettison) | https://apollojournals.org/alsj/a11/a11.posteva.html |
| ALSJ-LAUNCH | ALSJ, "The Return to Orbit" (lift-off) | https://apollojournals.org/alsj/a11/a11.launch.html |
| ALSJ-GAITS | ALSJ, Apollo 11 gaits | https://apollojournals.org/alsj/a11/a11.gaits.html |
| ALSJ-IMG | ALSJ Apollo 11 Image Library, captions for AS11-40-5850 to 5970 | https://apollojournals.org/alsj/a11/images11.html |
| VP-PHOTOGRAM | V. Pietrobon (Pustynski), "Apollo 11 photogrammetric mapping", ALSJ | https://apollojournals.org/alsj/a11/a11Photogrammetry.html |
| VP-MAP | Pietrobon photogrammetric site map, 24 Jan 2012 (PDF and small GIF) | https://apollojournals.org/alsj/a11/a11photomapVP120124.pdf and https://apollojournals.org/alsj/a11/a11photomapVP120124sm.gif |
| VP-LROC-OVERLAY | 1978 USGS map and Dec 2009 LROC image with the traverse overlaid | https://apollojournals.org/alsj/a11/a11comp1978-2012-Dec09paths.jpg |
| PSR | Apollo 11 Preliminary Science Report, NASA SP-214 (1969): summary, Crew Observations, Geologic Setting (Shoemaker et al.), Soil Mechanics (Costes et al.), Solar Wind | https://apollojournals.org/alsj/a11/as11psr.pdf |
| PSR-MAP | PSR Figure 3-15, preliminary map of EVA photographs | https://apollojournals.org/alsj/a11/a11prsci3-15.gif |
| PRESSKIT | Apollo 11 Press Kit (NASA, July 1969) | https://apollojournals.org/alsj/a11/A11_PressKit.pdf |
| LMNEWS | Grumman Apollo News Reference, Lunar Module section LV-1 to LV-17 | https://apollojournals.org/alsj/LM04_Lunar_Module_ppLV1-17.pdf |
| LMNEWS-MP | Grumman Apollo News Reference, Main Propulsion | https://apollojournals.org/alsj/LM09_Main_Propulsion_ppMP1-22.pdf |
| LM5S | LM-5 Structures training drawings (MSC Flight Control Division, May 1969), incl. equipment locations and MESA stowage list | https://apollojournals.org/alsj/a11/a11LM5structures.pdf |
| EASEP-BG | Bendix EASEP Press Backgrounder (April 1969) | https://apollojournals.org/alsj/a11/a11EASEP.pdf |
| PSEP-NASM | PSEP drawing with dimensions measured by A. Needell, NASM, 13 July 2010 | https://apollojournals.org/alsj/a11/a11PSEP_NASM.jpg |
| HASS | ALSJ, "Hasselblad Cameras" (Apollo 11) | https://apollojournals.org/alsj/a11/a11-hass.html |
| CAMS | ALSJ, Apollo 11 LM cameras and magazines | https://apollojournals.org/alsj/a11/a11LM-Cams-Mags.html |
| NSSDC70-06 | NSSDC Report 70-06, "Apollo 11 Lunar Photography" (1970), pages 2–4 | https://apollojournals.org/alsj/a11/a11nssdc70-06.html (pages nssdc70-06-02.jpg to -04.jpg) |
| ARTIFACTS | ALSJ, Returned Eagle Artifacts | https://apollojournals.org/alsj/a11/a11ReturnedEagleArtifacts.html |
| CAT | NASA History Office, Catalogue of Manmade Material on the Moon (2012) | https://www.nasa.gov/wp-content/uploads/static/history/FINAL%20Catalogue%20of%20Manmade%20Material%20on%20the%20Moon.pdf |
| FLAG-PLATOFF | A. Platoff, "Where No Flag Has Gone Before", NASA CR-188251, on the ALSJ | https://apollojournals.org/alsj/alsj-usflag.html |
| FLAG-COND | ALSJ, "Condition of the Apollo flags" | https://apollojournals.org/alsj/ApolloFlags-Condition.html |
| PLAQUE | Lunar plaque (Wikipedia), and Collectors Weekly article on the plaque | https://en.wikipedia.org/wiki/Lunar_plaque and https://collectorsweekly.com/stories/45012-vintage-moon-plaque-reproduction |
| DPS-WIKI | Descent propulsion system (Wikipedia) | https://en.wikipedia.org/wiki/Descent_propulsion_system |
| LROC-484 | LROC, "A Stark Beauty All Its Own" (M175124932R, 7 March 2012) | https://lroc.im-ldi.com/images/484 |
| LROC-65 | LROC, "High Noon at Tranquility Base" (9 Nov 2009) | https://lroc.im-ldi.com/images/65 |
| LROC-929 | LROC, "What a Blast! – Revisiting the Chang'e 3 Landing Site" | https://lroc.im-ldi.com/images/929 |
| CLEGG | R. N. Clegg et al., "Effects of rocket exhaust on lunar soil reflectance properties", Icarus 227 (2014) 176–194 (figures taken from the abstract as returned by search) | (journal article; no open URL checked) |
| CLEGG-ASCE | Clegg et al., "Photometric Analysis of the Apollo Landing Sites", Earth and Space 2012 | https://ascelibrary.com/doi/10.1061/9780784412190.025 |
| CE3 | Clegg-Watkins et al., Icarus 273 (2016) 84–95, Chang'e-3 site photometry | https://doi.org/10.1016/j.icarus.2015.12.010 |
| ILRS-A11 | ILRS, Apollo 11 reflector information | https://ilrs.gsfc.nasa.gov/missions/satellite_missions/current_missions/ap11_reflector.html |
| MURPHY2010 | T. Murphy et al., "Long-term degradation of optical devices on the Moon", Icarus 208 (2010) 31–35 | https://arxiv.org/abs/1003.0713 |
| HV87 | P. Helfenstein & J. Veverka, "Photometric properties of lunar terrains derived from Hapke's equation" (Icarus 72, 1987), NASA summary with Table 1 | https://ntrs.nasa.gov/api/citations/19870013999/downloads/19870013999.pdf |
| SATO-README | LROC WAC Hapke parameter map README (Sato et al. 2014) | https://pds.lroc.im-ldi.com/data/LRO-L-LROC-5-RDR-V1.0/LROLRC_2001/DATA/SDP/WAC_HAPKEPARAMMAP/WAC_HAPKEPARAMMAP_README.TXT |
| MINTON2019 | D. Minton et al., "The equilibrium size-frequency distribution of small craters ...", Icarus 2019 | https://arxiv.org/abs/1902.07746 |
| SP284 | NASA SP-284, Analysis of Surveyor 3 Material and Photographs Returned by Apollo 12 | https://www.nasa.gov/history/alsj/a12/AnalysSurvIIIMtrial.html |
| HASS-SITE | Hasselblad, "Hasselblad in space" | https://www.hasselblad.com/about/history/hasselblad-in-space/ |
| NASA-PHOTO | NASA History, "Astronaut still photography during Apollo" | https://www.nasa.gov/history/astronaut-still-photography-during-apollo |
| GAIT-PMC | Pavei et al. / gait analysis of Apollo astronauts (PLoS ONE 2009) | https://pmc.ncbi.nlm.nih.gov/articles/PMC2719915 |
| WRAL | WRAL, "Sole of a Lunar Landing" (overshoe sole) | https://www.wral.com/story/18516862/ |
| NSSDC-MOON | NASA NSSDC Moon Fact Sheet | https://nssdc.gsfc.nasa.gov/planetary/factsheet/moonfact.html |
| NSSDC-EARTH | NASA NSSDC Earth Fact Sheet | https://nssdc.gsfc.nasa.gov/planetary/factsheet/earthfact.html |
| SUNLIGHT | Sunlight (Wikipedia): solar illuminance constant 128 klx | https://en.wikipedia.org/wiki/Sunlight |
| EPHEMERIS | JPL DE421 and NAIF lunar frame kernels (moon_080317.tf, pck00008.tpc, moon_pa_de421_1900-2050.bpc), computed with Skyfield | https://naif.jpl.nasa.gov/pub/naif/generic_kernels/ |

## 10. Known conflicts and open questions

- **Little West diameter**: 33 m (PSR geology), "about 30 m" (ALSJ), 70–80 ft = 21–24 m (Armstrong's estimate), roughly 34 × 40 m on the LROC overlay. Use 33 m, or 33 × 38 m if you want the slight N–S elongation.
- **Double Crater size**: the PSR's 15 × 8 m conflicts with the photogrammetry (two overlapping components of 10–14 m each). Use the photogrammetry.
- **TV position**: 1969 map vs later maps differ by ~2.5–4 m; the ALSJ text says "about 20 m". Use the VP map: its flag-to-TV distance comes out at 14.2 m, which matches Pietrobon's stated 14.3 m. Treat the TV position as ±1 m.
- **LRRR x position**: VP map −2.4 m, catalogue −1.2 m. Use −1.8 ± 0.8 m.
- **Descent-stage "diameter"**: 13 ft 10 in vs 14 ft 1 in in Grumman vs NASA documents.
- **Seismometer canister height**: 15 in (Bendix brochure) vs 9 in (NASM measurement of the flight spare). The NASM drawing is the measured one.
- **Press kit camera list**: the pre-flight press kit lists "two Hasselblad 70mm lunar surface superwide angle cameras" (38 mm); the surface camera actually used was the Data Camera with the 60 mm Biogon.
- **Not found**: MESA dimensions, per-panel blanket specifications, exact positions of the PLSSs, the Hasselblad and ALSCC bodies, the tools and the memorial packet. All positions given for those are estimates.
