# Stahl House (Case Study House #22) and the Los Angeles night view: build reference

The goal of this document: let a programmer build Pierre Koenig's Stahl House (1960) and the city below it in a real-time renderer, using only numbers. Units are metres. +Y is up.

## How to read the tags

Every number carries one of three tags:

- **[S: KEY]**: taken from a source. KEY points to a URL in section 6.
- **[C: …]**: I calculated it from sourced data (for example a bearing from two sourced coordinates). The method is given.
- **[E: …]**: my estimate. The method is given. Treat these as adjustable.

Feet are converted at 1 ft = 0.3048 m. One 20-ft structural bay = **6.096 m**.

## Coordinate frame used everywhere

- **Origin** = the north-west corner of the living wing's column grid. This is where the line of the street wall (north face of the house) meets the line of the living wing's west glass wall. **[E: chosen for convenience]**
- **+X = east, +Y = up, +Z = south.** This is a right-handed frame. Looking south means looking along +Z.
- **Y = 0** is the finished floor of the house. That floor is about **240 m above sea level** (section 1).
- **Bearing to direction vector**: for a compass bearing β (degrees true, clockwise from north), the unit direction is `(sin β, 0, −cos β)`. So north = (0,0,−1), east = (1,0,0), south = (0,0,1).
- **Bearing + distance to position**: X = d·sin β, Z = −d·cos β.
- **City ground height in this frame**: Y = (elevation above sea level) − 240.
- **Origin on the globe**: about 34.10054° N, 118.37017° W. **[C: from the OpenStreetMap / LA County roof outline, NE roof corner at 34.100547, −118.370092, shifted 6.7 m west for the 2-ft east overhang] [S: OSM]**
- **House rotation**: the house is turned about 1° counter-clockwise from true north–south. +Z (the length of the living wing) points to bearing ≈ 179°. For building, treat the house as aligned to true north–south. **[C: slope of the north and east edges of the OSM roof outline: 0.44 m over 23.9 m and 0.46 m over 23.6 m] [S: OSM]**

---

## 1. Site

| Item | Value | Tag |
|---|---|---|
| Address | 1635 Woods Drive, Los Angeles, CA 90069 (Hollywood Hills, above West Hollywood) | [S: NRHP] |
| Latitude / longitude (point on the house) | 34.100437° N, 118.370178° W | [S: NRHP] |
| Elevation of the floor / pool terrace | 239.0 m at the house centre, 238.8 m at the pool terrace (USGS 1 m terrain model). OpenStreetMap tags the building `ele=242.7`. **Use 240 m.** | [S: USGS], [S: OSM] |
| Lot size | about 86 × 150 ft (26 × 46 m) per Wikipedia; 81 × 123 ft per Docomomo | [S: WP], [S: DOCO] |
| Drop to the bottom of the cliff | about 125 ft (38 m) | [S: WP] |
| Height above the flats | ~120 m above Sunset Blvd, ~160 m above Santa Monica Blvd, ~190 m above Beverly Blvd and Wilshire Blvd (see table below) | [C: 240 m minus the USGS values below] |
| Direction the living wing points | Due south (bearing ≈ 179°). The living room is the south end of the wing. | [S: AA60 plan with north arrow; caption "South elevation of living area"], [S: OSM] |
| The cantilevered corner in Shulman's photo | The **south-west** corner of the living room. Its diagonal points about 225° (SW). The camera stands west of the living room and looks south. | [S: AA60 plan], [S: USC "Shulman looked south"], [C: section 3] |
| Which way the pool terrace faces | The pool sits in the inside corner of the L, **south-west of the corner**. It is open to the south and the west, toward the cliff edge. | [S: AA60 plan], [S: NRHP photo caption "West façade and Pool, camera facing East"], [S: OSM pool outline] |
| View width | "unobstructed view encompassing an angle of 240 degrees from the mountains to the sea" | [S: AA59a], [S: NRHP] |
| Area visible | about 100 square miles (260 km²) of LA County | [S: WP] |

**Warning about Wikipedia.** Wikipedia calls the living wing the "southern wing" and the bedrooms the "western wing", and puts the cliff on the east. That does not match the primary evidence. The 1959/1960 published plan has a north arrow. It shows the bedroom wing running east–west along the **north** (street) side, the living wing running north–south on the **east** side, and the pool to the south-west. The Arts & Architecture captions ("south elevation of living area"; master-bedroom storage "extends the whole length of the north wall"), the NRHP photo captions, and the LA County roof outline in OpenStreetMap all agree with the plan. **[S: AA60], [S: AA59a], [S: NRHP], [S: OSM]**

### Slope of the hillside below the living room

| Point (straight south of the house) | Elevation | Horizontal distance from the living room's south end | Average slope | Tag |
|---|---|---|---|---|
| Living room south end (34.10035) | 234 m (terrain under the slab edge) | 0 | – | [S: USGS] |
| 34.09995 | 205 m | ~44 m | ~33° (66 %) | [S: USGS], [C] |
| 34.0995 | 178 m | ~94 m | ~28° on this stretch | [S: USGS], [C] |
| Sunset Blvd at 34.09657 | 119 m | ~420 m | ~10° on this stretch | [S: USGS], [S: OSM-roads], [C] |

In short: a steep rocky drop of about 30–60 m within the first 50–100 m, then a gentler wooded and built-up slope down to Sunset Boulevard.

### What is directly below

- **Sunset Boulevard (the Sunset Strip)** crosses the house's north–south line **0.43 km due south** (Z ≈ 441 m), at 119 m elevation, so it lies **~120 m below the floor**. Here Sunset winds roughly east–west along the foot of the hills. **[S: OSM-roads], [S: USGS], [C]**
- **Sunset Tower Hotel** (Art Deco, 1931; 15 storeys; 195 ft = 59 m per the 1931 LA Times, 88 m per later databases) stands at bearing 196.5°, 0.63 km away. It is the lit tower at lower right in Shulman's 1960 frame. **[S: ST], [S: NOM], [C]**
- **N. Sweetzer Avenue** runs due south almost exactly on the house's line (X ≈ +15 m). It is the street "pointing straight away" from the house. **[S: OSM-roads], [C]**

### Elevation of the flats (for building the ground)

| Place | Elevation | Tag |
|---|---|---|
| Sunset Blvd, below the house | 119 m | [S: USGS] |
| Fountain Ave, below the house | 97 m | [S: USGS] |
| Santa Monica Blvd at La Cienega | 81 m | [S: USGS] |
| Melrose Ave at La Cienega | 58 m | [S: USGS] |
| Beverly Blvd at La Cienega | 50.5 m | [S: USGS] |
| Wilshire Blvd, below the house | 43.6 m | [S: USGS] |
| Wilshire Blvd at Fairfax | 50.4 m | [S: USGS] |
| I-10 freeway, below the house | 35.3 m | [S: USGS] |
| Basin floor beyond the I-10 | 30–40 m | [E: continuation of the trend above] |
| Baldwin Hills (scenic overlook) | ~156 m peak; 133 m measured at 34.009, −118.364 | [S: USGS] (133 m), [E] (156 m, commonly cited) |
| Downtown LA ground | 85–95 m | [E: general knowledge of the downtown terrain] |

---

## 2. The house

### 2.1 Overview

- One storey, L-shaped. Steel frame and glass on a concrete pad, with a rectangular-ish pool inside the L. **[S: NRHP]**
- Interior area **2,300 sq ft (214 m²)** **[S: AA60], [S: NRHP]**. Wikipedia also gives 2,200 sq ft. The layout below gives exactly 2,200 sq ft of enclosed floor. **[C]**
- Roof area including overhangs **4,000 sq ft (372 m²)**. **[S: AA60]**
- Bedroom wing: two bedrooms (the children's room can be split in two), along the north side. Living wing: kitchen, dining and living room, along the east side. Master bath, dressing area, service porch and guest bath sit at the junction (the NE corner). **[S: AA60], [S: NRHP]**
- Architect Pierre Koenig; engineer William Porush; contractor Robert Brady; interiors by Van Keppel-Green. Built May 1959 – May 1960. **[S: AA60], [S: SH]**

### 2.2 Structure

| Element | Value | Tag |
|---|---|---|
| Structural grid | 20 × 20 ft bays (6.096 × 6.096 m) | [S: AA60], [S: AA59b], [S: NRHP] |
| Columns | 4-inch H / "4" WF" steel columns, set 20 ft apart. They carry both gravity and earthquake loads. Section ≈ 106 × 103 mm (a modern W4×13). | [S: AA60], [S: AA59b]; section size [E: modern W4×13 equivalent]. NRHP's "40-inch" is a typo [S: WP]. |
| Beams | 12-inch Bethlehem light beams, "12" BMS 16.4#" (16.4 lb/ft), continuous, set 20 ft apart. Section ≈ 305 mm deep × 101 mm flange (a modern W12×16). | [S: AA59b], [S: AA60]; section [E: modern W12×16 equivalent] |
| Roof deck | "Five-inch-deep T-Steel roof deck", spans 20 ft between beams and cantilevers 7 ft over the terraces. Depth 127 mm. 2 in (51 mm) of rigid Fiberglas insulation on top. | [S: AA60], [S: AA59b] |
| Deck rib pitch | ~0.30 m (12 in) between ribs; ribs read as flat-bottomed bands ~50 mm wide | [E: counted ribs in the AA60 photos against the 20-ft bay] |
| Which way the ribs run | Bedroom wing: ribs run **north–south** (they span between the beams on the north and south lines, then cantilever south). Living wing: ribs run **east–west** (they cantilever ~8 ft west over the pool terrace). In Shulman's south-facing photo the ribs show as horizontal stripes. | [C: from "deck spans twenty feet and cantilevers seven feet over the terraces" [S: AA60] plus the plan's overhang positions], [S: AA60 photos] |
| Beam ends | The 12-inch beams run past the last columns into the overhangs and show their cut I-shaped ends at the roof edge (clearly visible in the AA60 photos) | [S: AA60 photos] |
| Roof overhangs | 7–8 ft (2.1–2.4 m) | [S: NRHP], [S: WP], [S: AA60 "cantilevers seven feet"] |
| Overhang per side (from the plan) | Bedroom wing south: 7.7 ft (2.35 m). Living wing west: 8 ft (2.44 m). Living wing south: 7 ft (2.13 m). Living wing east: ~2 ft (0.6 m). North (street) side: ~0. | [E: scaled from the AA60 plan using the 20-ft grid; the LA County roof outline agrees within ~0.3 m [S: OSM]] |
| Floor structure | Concrete slab with copper radiant-heat coils | [S: AA60] |
| Cantilever | 30-inch-deep (0.76 m) reinforced concrete beams cantilever "as much as ten feet" (3.05 m) to carry the steel columns and slab. The footings sit 5–7 ft back from the columns, away from the edge. | [S: AA60], [S: AA59b] |
| Cantilever (other figures) | 8 ft or 10 ft depending on the source; first designed at 18 ft and cut to 10 ft for city approval | [S: WP] |
| Where the cantilever is | The last 10 ft of the living wing (Z = 18.29 → 21.34 m) is a half bay that rides on the cantilevered concrete beams, out over the rock | [E: from the AA60 plan, which shows columns at 60 ft and 70 ft, plus the 10-ft figure] |

### 2.3 Heights (none are published; all are estimates)

| Height | Y (m) | Tag |
|---|---|---|
| Finished floor, inside and on the terraces (flush sills) | 0.00 | [E: Koenig used flush sliding-door sills; the photos show no steps] |
| Glass head = underside of beams | **2.44** (8 ft) | [E: in Shulman's frame the south glass is 600 px wide (20 ft) and 240 px tall; that gives 8.0 ft. Standard sliding doors of the period were up to 8 ft tall.] |
| Top of beams = underside of deck ribs (the ceiling) | 2.74 | [C: 2.44 + 0.305 beam depth] |
| Top of deck | 2.87 | [C: + 0.127] |
| Top of roof (insulation + roofing) | ~2.95 | [C: + 51 mm insulation + ~25 mm roofing (roofing thickness [E])] |
| Roof edge fascia band (seen from outside) | 2.74 → 2.95 (about 0.2 m tall) | [E] |
| Visible concrete under the cantilevered living room | 0.00 → −0.76 (30-in beams) | [S: AA60 for the 30-in depth] |

### 2.4 Plan layout in metres (build these rectangles)

Grid lines (column centres):

- **X lines**: −18.288 (west end of the carport), −12.192, −6.096, **0**, +6.096 **[E: from the AA60 plan; the bays are the 20-ft module [S: AA60]]**
- **Z lines**: **0** (north/street wall), 6.096, 12.192, 18.288, 21.336 (south glass of the living room) **[E: same method]**

Enclosed rooms (inside the glass/wall lines):

| Part | X from → to | Z from → to | Size | Notes | Tag |
|---|---|---|---|---|---|
| Carport (roofed, open) | −18.29 → −12.19 | 0 → 6.10 | 6.1 × 6.1 m | Entry to the house. "CHS" inscription. Later enlarged to fit two cars. | [S: WP]; position [E: plan] |
| Children's room | −12.19 → −6.10 | 0 → 6.10 | 6.1 × 6.1 m | Can be split into two. Solid wall on its west side (toward the carport). | [S: AA60]; position [E: plan] |
| Master bedroom | −6.10 → 0 | 0 → 6.10 | 6.1 × 6.1 m | Glass to the south (pool); full-length storage along the north wall | [S: AA60]; position [E: plan] |
| NE core: master bath, dressing, service porch, guest bath | 0 → 6.10 | 0 → ~5.0 | 6.1 × 5.0 m | Solid gypsum walls; sunken shower; blue tile | [S: AA60]; position [E: plan] |
| Living wing (kitchen, dining, living) | 0 → 6.10 | 6.10 → 21.34 | 6.1 × 15.2 m | Fully open, glass on the west, south and east | [S: AA60]; position [E: plan] |
| Kitchen block (cabinets + island) | 1.37 → 5.21 | 6.0 → 12.0 | 3.8 × 6.0 m | Freestanding "island" counters; luminous ceiling hangs over it | [S: AA60]; size [E: plan] |
| Dining zone | 0 → 6.10 | ~12.2 → ~15.0 | – | Between kitchen and fireplace | [E: plan] |
| Freestanding fireplace | 2.32 → 4.54 | 15.12 → 16.12 | 2.2 × 1.0 m | Splits dining from living; planter on its east side (X 4.54 → 5.6) | [S: AA60]; size [E: plan] |
| Living room | 0 → 6.10 | ~16.2 → 21.34 | 6.1 × ~5.1 m | The last 3.05 m is the cantilever | [E: plan] |
| Main entry door | at X = 0 | Z ≈ 7.3 | – | On the living wing's west glass, opposite the kitchen | [E: plan entry symbol] |

Check: bedroom wing 18.29 × 6.10 + living wing 6.10 × 15.24 = 204.4 m² = 2,200 sq ft. **[C]**

Roof (top surface at Y ≈ 2.95; build it as an L of two slabs):

| Roof part | X from → to | Z from → to | Tag |
|---|---|---|---|
| Bedroom-wing roof (also covers the carport and the entry walk) | −18.29 → +6.71 | 0 → +8.45 | [E: plan; overhangs from 2.2]. LA County outline: 27.9 ft (8.5 m) deep [S: OSM] |
| Living-wing roof | −2.44 → +6.71 | 0 → +23.47 | [E: plan]. LA County outline: 77 ft (23.6 m) long, 29.5 ft (9.0 m) wide [S: OSM] |

Check: the union is about 3,800 sq ft, against the published 4,000 sq ft. **[C], [S: AA60]**

Columns (4-inch H, from floor to the underside of the beams, Y 0 → 2.44):

- Bedroom wing, south line Z = 6.096: X = −18.288, −12.192, −6.096 (0 and 6.096 are shared with the living wing). The north-line columns (Z = 0) are hidden inside the solid street wall. **[E: plan]**
- Living wing, both lines X = 0 and X = 6.096: Z = 6.096, 12.192, 18.288, 21.336. **[E: plan; the dots on the plan]**
- Beams run along every column line. Extend each beam 2.1–2.4 m past its last column into the overhang. **[S: AA60 photos]; length [E]**

### 2.5 Walls and glazing

- **The only solid outside wall faces the street**: the full north side of the bedroom wing (X −12.19 → +6.10 at Z = 0) and the west end of the children's room. It is clad outside in exposed **Robertson steel wall decking with vertical ribs**, the same profile as the roof deck turned on end, with gypsum board inside. **[S: AA60], [S: WP]**. The NE core also has solid walls on its east side (Z 0 → 5.0 at X = 6.10). **[E: plan]**
- **All other outside walls are floor-to-ceiling plate glass**, broken only by the thin columns and the sliding-door frames. Glass is about 70 % of the facade area. **[S: AA60], [S: WP]**
- **Every glass panel is a sliding door** (Bellevue steel sliding doors with welded steel frames). **[S: AA60]**
- **Panel width**: two panels per 20-ft bay, so each panel is ~3.05 m (10 ft) wide and 2.44 m tall. **[E: in Shulman's frame the south glass of the living room shows one central meeting stile, at x = 505–515 px between 200 and ~815 px]**. Wikipedia only says the panels were the largest on the market. **[S: WP]**
- **Frame members**: door frames ~50 mm wide in face view; columns ~103 mm. **[E: from the photos, relative to the 4-in columns]**
- Inside, some partitions are door height with glass above, so the ceiling reads as continuous. **[S: AA60]**

### 2.6 Pool, terraces, bridges, paving

The pool fills the inside of the L. It was a late addition the bank required. **[S: WP], [S: AR review]**

| Part | X from → to | Z from → to | Tag |
|---|---|---|---|
| Pool, north strip | −13.2 → −1.55 | 8.6 → 12.17 | [E: AA60 plan, scaled] |
| Pool, west block | −13.2 → −6.10 | 12.17 → 15.9 | [E: AA60 plan] |
| Terrace jutting into the pool from the living wing (the "T" on the plan) | −6.10 → 0 | 12.17 → 16.8 | [E: AA60 plan] |
| Inlet 1 (water runs north under the entry walk to near the bedroom glass) | −12.4 → −9.05 | ~6.4 → 8.6 | [E: AA60 plan] |
| Inlet 2 | −3.3 → −1.4 | ~6.4 → 8.6 | [E: AA60 plan] |
| Concrete bridge slabs over the inlets (part of the entry walk) | same X as each inlet | 6.9 → 7.8 (0.9 m wide), top at Y = 0 | [S: AA60 "concrete entry walk which spans inlets of the pool at two places"], [S: NRHP "concrete footbridge"]; size [E: plan] |
| Entry walk / bedroom terrace (under the roof overhang) | −18.3 → 0 | 6.10 → 8.45 | [E: plan] |
| Living wing west terrace (under the overhang) | −2.44 → 0 | 6.10 → 23.5 | [E: plan] |

- **Cross-check**: the OpenStreetMap pool outline puts the pool's north edge at Z ≈ 8.5 m, west edge at X ≈ −12.0 m, east edge at X ≈ −2.1 m, south edge at Z ≈ 14.8 m, with a notch at the south-east corner from Z ≈ 12.3 m. That matches the plan within about 1 m. **[S: OSM pool way], [C]**
- **Published dimensions disagree**: Wikipedia gives "about 20 by 26 feet (6.1 by 7.9 m)". The plan's whole water area is about 11.7 × 7.3 m (≈ 68 m²). Use the plan. **[S: WP], [C]**
- **Depth**: 2 ft to 9 ft (0.61 → 2.74 m). Water surface at Y ≈ −0.15. **[S: WP]** for depth; water level [E]
- **Edges**: the terraces "extend into and overhang the pool area", so the edge is a thin cantilevered concrete lip with a dark shadow line, not a separate coping stone. Lip ~0.1 m proud of the pool wall, slab ~0.1 m thick. **[S: AA60]** for the overhang; sizes [E: photos]
- **Fittings**: a diving board and a chrome ladder on the south side. **[E: AA60 p.14 photo]**
- **Paving**: light, smooth concrete, flush with the interior floor. Joints are sparse and follow the structural lines. **[E: AA60 photos; no source describes a paving pattern]**. Suggest joints on the 20-ft grid lines with mid-bay joints every ~3 m.
- **Pad edge**: south of the pool and around the south-west, a low concrete curb sits at the top of the drop, with no railing in the 1960 photos. Narrow terraced gardens step down the south and west slopes. **[S: WP] (gardens)**; curb [E: AA60 photos]

### 2.7 Interior: fireplace, kitchen, finishes, colours

- **Fireplace**: freestanding, "framed with 4" steel angles", "open on four sides above a raised stone fire-box"; steel flue and chimney; gypsum-board outer panels. **[S: AA60]**. Build: a stone hearth/firebox ~0.45 m high, an open zone above it, and a rectangular gypsum-clad hood box hanging from the ceiling down to ~Y 1.5 m. Its plan footprint is in 2.4. **[E: hood height from photos]**
- **Kitchen**: freestanding "island" counters; Arcware cabinets with welded aluminium frames and pre-cut wood panels; two stainless sinks; electric appliances (General Electric, painted **pink** in 1960, replaced in 1984). Wood originally Philippine mahogany, later oak. **[S: AA60], [S: WP]**
- **Hanging luminous ceiling over the kitchen**: "Hanging plastic illuminated ceiling helps define the kitchen area and hides mechanical equipment." Build: a glowing translucent panel covering the kitchen block (3.8 × 6.0 m) at about Y 2.3 m, with a dark gap above it to the deck. **[S: AA60]** for the feature; size and height [E]
- **Sliding "Glide-All" doors** can close the kitchen off. **[S: AA60]**
- **Colours as built (1960)**: "The overall color is **light tan** and the trim its **dark counterpart**." **[S: AA60]**. Suggested values: steel, deck soffit and gypsum ≈ light tan `#D9CDB4`; trim (fascia edges, some frames) ≈ dark brown `#4A3C2F`. **[E: colour picks matching that text]**
- **Bathrooms**: 4 × 4 in mosaic tile; floor and one wall light blue, other walls "granite color". **[S: AA60]**
- **Floor**: concrete slab with radiant heat. The finish is not documented. In the 1960 photos the interior floor reads mid-to-dark grey, under textured area rugs. **[S: AA60]** (slab); finish [E: photos]
- **Today's colours**: not verified in this research. Recent photos commonly show the steel in off-white / light warm grey. **[E: unverified]**

### 2.8 Furniture (1960 shoot)

- All furnishings were by **Van Keppel-Green**: steel-framed, upholstered, in lacquer colours "sage brush, Jamaica brown, white opal, and black", with rugs keyed to an earthy scheme. They were taken away after the shoot because the Stahls could not afford them. **[S: AA60], [S: WP]**
- **In Shulman's south-facing night frame**: a low square white-framed coffee table (~1.2 × 1.2 m, ~0.38 m high) sits on a dark shaggy rug in the middle of the living room. A long low sofa with a dark seat runs along the south glass toward the south-west corner. A low planter/cabinet sits against the south glass. Place the table at about X 2.5, Z 19.0 and the sofa along Z ≈ 20.6, X 2.0 → 5.0. **[E: from the AA60 night photo, using the section 3 camera]**
- **The two women** (Ann Lightbody and Cynthia Murfee) sit in the living room near the south-west glass corner, "conversing and lounging", in pale cocktail dresses. Place them at about X 1.5–4.0, Z 19–20.5. **[S: USC]** for names and pose; **[S: WP]** "seated in a corner"; dress colour and positions [E: from memory of the print; check against the image]
- The A&A version of the frame (no women) also shows outdoor lounge chairs and a slatted chaise on the pool terrace in other views. **[S: AA60 photos]**

### 2.9 Lights

| Light | Value | Tag |
|---|---|---|
| Globe pendants | **3** spherical lamps hung from the ceiling, wiring through the roof. Made by Prescolite ("Prescolite fixtures seem to hang in space"). | [S: WP], [S: AA60] |
| Globe material | Opal (milky white) glass sphere; diffuse, even glow | [E: period Prescolite globes; matches the photos] |
| Globe diameter | **~0.5 m (20 in)**; plausible range 0.45–0.6 m | [E: in the night frame the near globe is ~2× the 12-in header beam seen at a similar distance] |
| Hanging height | Globe centre ~2.1 m above the floor; bottom ~1.85 m; stem/cord ~0.4 m to the ceiling | [E: same photo and camera geometry] |
| Globe positions | All in the living wing, roughly on its centre line X ≈ 3.0: one over dining (Z ≈ 13.0), one by the fireplace/living area (Z ≈ 17.0), one over the south-west seating (Z ≈ 19.5) | [E: from the AA60 interior and night photos; exact positions are not published] |
| Reflections | The glass walls throw back repeated reflections of the globes. One "second globe" in Shulman's frame is a reflection. | [S: AR "repeated reflection of a hanging orb"] |
| Kitchen luminous ceiling | Glowing translucent panel, see 2.7 | [S: AA60] |
| Pool light | One or two underwater lamps, warm white, lighting the water from the inside | [E: standard for a 1960 Catalina pool; not documented] |
| Soffit lights | A few small cylinder downlights in the roof overhang over the terraces | [E: small round fixtures visible on the soffit in the AA60 p.14 photo] |
| Bedrooms | Interior lamps behind the south glass, warm 2700 K | [E] |

---

## 3. The Shulman photograph (camera preset)

### Facts

- Taken by Julius Shulman, Getty job no. 2980, on the evening of **May 9, 1960** (Getty / Stahl family). One account says "a July night". **[S: WP], [S: SH], [S: USC]**
- 4×5 view camera (one source says a Sinar). Exposure **7 minutes** (Wikipedia) or **7.5 minutes** (Architectural Record, USC); Fstoppers says "a reported five minutes". **[S: WP], [S: AR], [S: USC], [S: FS]**
- **Method**: a double exposure on one sheet. With the room dark, the city was exposed for ~7 minutes. Then the assistant, standing inside, lit the women and the room with a flash/strobe and worked the wall switch for the globe lights. The flash's reflection is hidden behind a structural member. **[S: USC], [S: FS], [S: AR]**
- **Direction**: "Shulman looked south." Wikipedia: he set up "just outside the house, aligning his lens so it paralleled the street grid below." **[S: USC], [S: WP]**
- First published in *Arts & Architecture*, June 1960, in a version **without** the women (p.16, photo 3). **[S: WP], [S: AA60]**
- The print is 5:4 (LACMA print 14 7/8 × 12 1/16 in). **[S: LACMA]**

### Camera solved from the published frame

I took three known things from the A&A night photo and solved the camera from them: the Sunset Tower base (bearing 196.5°, 0.63 km, ~118 m elevation), the horizon line, and the 20-ft-wide south glass. **[C: pinhole camera; method in the notes below]**

| Parameter | Value | Tag |
|---|---|---|
| Position | **X = −0.3, Y = 1.43, Z = 9.6** (on the west terrace, just outside the living wing's west glass, beside the kitchen; about 11.7 m north of the living room's south glass) | [C] |
| Heading | bearing **≈175°** (5° east of due south) | [C] |
| Pitch / roll | 0° / 0°. The horizon sits on the frame's centre line, as with an unshifted view camera. | [C] |
| Horizontal field of view | **≈66°** | [C] |
| Vertical field of view | ≈55° for the full 5:4 sheet; ≈45° for the 1.57:1 crop A&A printed | [C] |
| Lens | about a **90 mm** lens on 4×5 (a 120 mm image width at 66° → 92 mm) | [C] |
| Check | Predicted image positions: the south glass's two edges at x ≈ 234 px and 815 px; the fireplace hood at the left edge. Measured: 200 and ~815 px; a dark hood mass at x 75–200 px. Sunset Tower's top predicted at −5.95°, measured −6.5°. | [C] |

**What's in frame (left to right)**: a near dark column and the fireplace hood at the far left; the lit living room seen at a grazing angle through the west glass (rug, white coffee table, sofa, two globes, one of them a reflection); the south glass wall with its central stile; a near sliding-door frame and a column just right of centre (on the west glass line, seen end-on); then open terrace and the drop. Beyond: the city grid fills the whole lower half. The receding north–south streets converge toward the frame centre. Sunset Tower is bright at lower right (x ≈ 82 % of the width, about 6–11° below the horizon). The roof-deck ribs run across the top of the frame as horizontal bands, continuous inside and out. **[S: AA60 photo], [C]**

**Exposure look, for a two-pass render**:

- *City pass*: a long exposure. Street lights are points that bloom softly. Moving cars become continuous light streaks along the boulevards and the curving hill road at lower right. The sky is dark grey with a bright haze band at the horizon. No stars. **[S: AA60 photo]**; rendering advice [E]
- *Interior pass*: one bright flash from inside, near the camera side of the room. Crisp, slightly cool white. Falls off with distance. Hard reflections in the glass. The globes glow on their own. **[S: USC]**; falloff and colour [E]
- In B&W the city reads near-white and the interior mid-grey with bright highlights.

**Sky that night (for a 1960 preset)**: the Moon was about 98 % full. At 21:00 PDT it stood ~30° high at azimuth ~128° (south-east), to the left of and above Shulman's frame. Sunset was ~19:45 PDT; full darkness (sun 18° below the horizon) came after ~21:20 PDT. **[C: low-precision sun and moon formulas (Schlyter), ±1–2°, for 34.10° N, 118.37° W, PDT = UTC−7]**

---

## 4. The view

### 4.1 Basic geometry

- Eye height on the terrace: ~241.6 m above sea level. **[C: 240 + 1.6]**
- Distance to the sea-level horizon: ~55 km plain geometry, ~60 km with normal refraction. **[C: 3.57·√h and 3.86·√h km]**
- Everything near the horizon is a fraction of a degree up or down. Downtown's tallest tower top is only +0.9° above level. The city floor lies 0.5–11° below level. **[C]**
- Looking straight down the slope: Sunset Blvd is −15.6° below level (120 m drop at 0.43 km). Wilshire is −2.8° (198 m at 4.06 km). The I-10 is −1.6° (206 m at 7.2 km). **[C]**

### 4.2 The receding lines of light directly below

**East–west boulevards**: these cross the view left to right, and with distance they bunch up toward the horizon. Z is the distance due south of the house origin.

| Street | Z (m) | Elevation | Notes | Tag |
|---|---|---|---|---|
| Sunset Blvd (the Strip) | 441 | 119 m | Winds along the foot of the hills; very bright (billboards, signs) | [S: OSM-roads], [S: USGS] |
| Fountain Ave | 689 | 97 m | | [S: OSM-roads], [S: USGS] |
| Santa Monica Blvd | 1,091 | ~81 m | East–west through West Hollywood; turns south-west (heading ~229°) at Doheny into Beverly Hills toward Century City | [S: OSM-roads], [C] |
| Melrose Ave | 1,871 | ~58 m | | [S: OSM-roads] |
| Beverly Blvd | 2,716 | ~50 m | | [S: OSM-roads] |
| W 3rd St | 3,092 | | | [S: OSM-roads] |
| Wilshire Blvd | 4,059 | 44 m | Lined with mid- and high-rises (Miracle Mile, then Koreatown to the east, Beverly Hills/Westwood to the west) | [S: OSM-roads], [S: USGS] |
| San Vicente Blvd | ~4,140 (crossing) | | Runs diagonally (north-west to south-east) here | [S: OSM-roads] |
| Olympic Blvd | 4,621 | | | [S: OSM-roads] |
| Pico Blvd | 5,368 | | | [S: OSM-roads] |
| Venice Blvd | 6,764 | | | [S: OSM-roads] |
| I-10 Santa Monica Freeway | 7,231 | 35 m | Continuous band of car lights | [S: OSM-roads], [S: USGS] |

**Spacing**: the major east–west boulevards are ~0.4–0.9 km apart (a half-mile grid). Between them run residential streets every ~190–240 m (north of Beverly) and ~90–110 m (south of 3rd St). **[S: OSM-roads], [C]**

**North–south avenues**: these run straight away from the house toward the horizon. X is the offset from the house, measured where each street crosses lat 34.0748 (Z ≈ 2.85 km). Bearing from the house = 180° − atan(X / Z).

| Street | X (m) | Seen at Z = 1 km | Seen at Z = 5 km | Tag |
|---|---|---|---|---|
| Doheny Dr | −1,804 | 241° | 200° | [S: OSM-roads], [C] |
| Robertson Blvd | −1,253 | 231° | 194° | [S: OSM-roads], [C] |
| La Cienega Blvd | −588 | 210° | 187° | [S: OSM-roads], [C] |
| Kings Rd | −181 | 190° | 182° | [S: OSM-roads], [C] |
| **Sweetzer Ave** | **+15** | **179°** | **180°** | [S: OSM-roads], [C] |
| Crescent Heights Blvd | +399 | 158° | 175° | [S: OSM-roads], [C] |
| Laurel Ave | +499 | 153° | 174° | [S: OSM-roads], [C] |
| Fairfax Ave | +806 | 141° | 171° | [S: OSM-roads], [C] |
| Gardner St | +1,562 | 123° | 163° | [S: OSM-roads], [C] |
| La Brea Ave | +2,409 | 113° | 154° | [S: OSM-roads], [C] |
| Highland Ave | +2,905 | 109° | 150° | [S: OSM-roads], [C] |
| Western Ave | +5,623 | 100° | 132° | [S: OSM-roads], [C] |

- **Residential streets between the arterials** in West Hollywood / Fairfax are evenly spaced **~93–100 m** apart. From La Cienega eastward: Croft, Orlando, Kings, Flores, Sweetzer, Harper, La Jolla, Kilkea, Crescent Heights, Laurel, Edinburgh, Hayworth, Fairfax. The same ~100 m spacing continues east of Gardner to Highland. **[S: OSM-roads]**
- These streets run within 0.5° of true north–south (Fairfax 179.6°, Doheny 180.0°). La Cienega is tilted ~3°. **[S: OSM-roads], [C]**
- Most of these streets start at Sunset or Fountain (the foot of the hills) and run south to Beverly / 3rd / Wilshire. **[E: general map knowledge]**

### 4.3 Grid orientation and blocks

| Area | Grid | Tag |
|---|---|---|
| West Hollywood, Fairfax, Beverly Grove, Miracle Mile, Hancock Park | True north–south / east–west | [S: OSM-roads] |
| Beverly Hills flats (west of Doheny, X < −1.8 km) | Mostly true N–S (Maple, Palm, Oakhurst at 179.7–179.8°), crossed by diagonals (Santa Monica Blvd ~49°/229°, Alpine ~150°) | [S: OSM-roads] |
| Century City | Its own rotated layout (Avenue of the Stars etc.) | [E] |
| Downtown LA (11–13 km at ~114–119°) | Rotated **~37.5° clockwise**: "north–south" streets (Broadway, Spring, Hill, Grand) run at 37.5° / 217.5°; numbered streets at ~127.6° / 307.6° | [S: OSM-roads] |
| South of the I-10 toward the Baldwin Hills | N–S grid continues; La Cienega bends south-west into the Baldwin Hills gap | [E] |

**Typical block**: ~100 m east–west (between N–S streets) × 190–240 m north–south in West Hollywood. South of 3rd St the long side turns east–west (~90 m N–S spacing). Alleys often split the blocks. **[S: OSM-roads], [C]**; alleys [E]

### 4.4 Street lights and traffic

| Era | Main source | Colour | Tag |
|---|---|---|---|
| 1960 (Shulman) | Mix of incandescent and new mercury vapour. LA moved from incandescent to mercury vapour "in the 1950s and 1960s". Nationally in 1964, ~60 % of street lights were incandescent and ~39 % mercury. | Incandescent ~2700 K warm yellow-white; mercury blue-green-white | [S: LALIGHTS (search excerpt)], [S: HIST-US (search excerpt)] |
| 1970s → ~2010 | High-pressure sodium (HPS), ~95 % of City of LA lights before 2009 | Amber / "sepia", ~2000–2100 K | [S: LALIGHTS], [S: ARCHM] |
| 2009 → today | LED. The City converted 165,000 fixtures from Feb 2009 to Mar 2016 (about 215,000 lights in all). It chose **4000 K**, "closest to the color temperature of the moon at night". LA County (unincorporated areas) used **2700 K**. | Neutral white (City), warm white (County) | [S: ARCHM], [S: LACO] |

- West Hollywood is its own city. Its exact LED colour temperature was not found; assume 3000–4000 K. **[E]**
- **Suggested sRGB tints** (blackbody approximations): 4000 K ≈ (255, 206, 166); 3000 K ≈ (255, 180, 107); 2700 K ≈ (255, 169, 87); HPS ≈ (255, 150, 45); mercury ≈ (200, 235, 255) with a green cast. **[E: standard blackbody-to-sRGB tables]**
- **Spacing** (no City figure found): arterials ~30–40 m, staggered on both sides, poles 9–10 m; residential streets ~45–60 m, on one side or staggered, poles 6–8 m (some old decorative "electroliers" ~4–5 m). Extra lights at intersections. **[E: typical IES-based US practice. LA County's guidelines confirm the staggered (wide streets) vs one-side (local streets) layouts [S: LACO-G], but the spacing table could not be read.]**
- **Traffic**: on each north–south avenue, northbound cars (east side, coming toward the house) show white headlights and southbound cars (west side) show red tail lights. On east–west boulevards both colours mix. Traffic signals add red/green/amber dots at every arterial crossing (~every 100–400 m). Boulevards also glow from storefronts and signs. **[E]**

### 4.5 Districts and towers

(The full numbers are in the table in section 5.)

- **Directly below (0.4–3 km, 150°–240°)**: West Hollywood. The very bright Sunset Strip; Sunset Tower at 196.5° / 0.63 km; Pacific Design Center (the "Blue Whale" and its green and red buildings) at 209° / 2.3 km; Cedars-Sinai at 200° / 3.0 km; Beverly Center (big boxy mall) at 193° / 2.9 km. **[S: NOM], [C]**
- **Wilshire corridor**: a chain of mid-rises along Z ≈ 4.06 km. Miracle Mile / LACMA at 166° / 4.2 km. It runs east through Hancock Park to **Koreatown** (Wilshire/Western 127° / 7.1 km; towers up to ~138 m, e.g. the Equitable Life Building) and west through Beverly Hills to **Westwood** (235° / 8.1 km). **[S: NOM], [S: TALL], [C]**
- **Century City**: 218–220°, 6.1–6.4 km. Century Plaza Towers (twin triangles, 174 m), Fox Plaza (150 m), Park Elm (170 m), Century City Center (172 m, 2026). **Not built in 1960**: it was still the 20th Century Fox back lot, so leave it dark for a 1960 preset. **[S: TALL], [S: NOM]**; 1960 status [E: development began after 1960]
- **Downtown LA**: 113–119°, 11.6–12.8 km. Wilshire Grand Center (335 m, 2017, lit crown/spire) at 118.9°; U.S. Bank Tower (310 m, lit crown) at 117.2°; Aon Center (262 m); City Hall (138 m) at 113.9°. **In 1960 only City Hall stood tall** (it was the tallest building in LA from 1928 to 1967), so make Downtown a low glow. **[S: TALL], [S: NOM], [C]**
- **Hollywood**: to the east-north-east. Capitol Records at 86° / 4.05 km (46 m). Hollywood & Vine ~3.8 km at ~91°. Much of it may be hidden behind the hillside east of the house. **[S: NOM], [C]**; visibility [E]

### 4.6 Freeways

| Freeway | Where it shows | Tag |
|---|---|---|
| **I-10 Santa Monica Fwy** | A straight east–west band of car lights at Z ≈ 7.2 km, from ~125° (toward the Downtown interchange with I-110, 127.5° / 11.7 km) to ~235° (toward the I-405 interchange, 214° / 9.7 km). Below that it curves north-west to Santa Monica. | [S: OSM-roads], [C]; extent [E] |
| **I-405 San Diego Fwy** | Runs roughly SSE along the Westside: Sepulveda Pass ~253° / 9.5 km, I-10 junction 214° / 9.7 km, then on toward LAX (~195° / 17 km). The northern part is largely hidden behind Beverly Hills / Century City; the southern part shows as a faint line. | [C]; visibility [E] |
| **US-101 Hollywood Fwy** | Through Hollywood (~91° / 3.8 km) to the Downtown four-level interchange (110.6° / 12.1 km). Mostly blocked by terrain or in a trench. | [C]; visibility [E] |
| I-110 Harbor Fwy | South from Downtown (~125–135°, 12–20 km), a faint line | [E] |
| I-105 | East–west just south of LAX (~19 km, 170–200°), faint | [E] |

### 4.7 LAX and the aircraft

- **LAX** centre at bearing 191.4°, 17.9 km. Runway thresholds ~187–195°. Runways run 083° / 263° true (heading 251° magnetic). Threshold elevations 98–119 ft. **[S: NOM], [S: AIRNAV], [C]**
- **Daytime and evening ("Westerly Operations")**: arrivals come from the **east** and departures leave west over the ocean. **[S: LAWA]**
- **Midnight to 6:30 a.m. ("Over-Ocean Operations")**: arrivals and departures both use the ocean side, so landing lights appear far to the south-west over Santa Monica Bay (~205–230°, 20–30 km). **[S: LAWA]**; bearings [C]
- **The arrival stream in the evening**: a line of bright landing lights on the extended runway centreline east of LAX (3° glide path), crossing the southern sky from left to right (east to west) as the planes descend into LAX. **[C: 3° glide; centreline extended from LAX at 083°]**

| Point on the approach | Bearing | Distance | Height | Elevation angle from the terrace |
|---|---|---|---|---|
| 30 km east of LAX | 117.9° | 29.8 km | ~1,650 m | +2.6° |
| 20 km east | 132.8° | 22.3 km | ~1,120 m | +2.2° |
| 10 km east | 158.4° | 17.6 km | ~600 m | +1.1° |
| Touchdown | ~188–195° | ~17–18 km | ~35 m | −0.7° |

**[C: geometry; heights = distance × tan 3° + threshold elevation, rounded up]**

- Spacing: 4–8 visible aircraft, ~5–10 km apart (2–3 minutes at ~150 knots). Each shows a bright white landing light, plus red/green navigation lights and a red beacon. **[E]**
- Departures in westerly flow climb away over the ocean at ~215–250°, then often turn south. **[E]**

### 4.8 The far horizon

| Feature | Bearing | Distance | Appearance at night | Tag |
|---|---|---|---|---|
| Baldwin Hills / Inglewood Oil Field | ~181–190° | 9–12 km | A **dark patch** in the carpet of lights (oil field and parkland), ridge ~130–156 m, a little below eye level (−0.6°) | [S: NOM], [S: USGS], [C] |
| SoFi Stadium | 170° | 16.6 km | Large glowing roof, lit on event nights | [S: NOM]; look [E] |
| South Bay (Hawthorne, Torrance) | 160–200° | 20–35 km | Dense, dimmer lights | [E] |
| Palos Verdes Peninsula | 171–185° | 33–44 km | Dark hill silhouette with sparse lights; top (San Pedro Hill, ~450 m) just above the horizon (+0.15°) | [S: NOM], [C]; look [E] |
| Port of LA / Long Beach | 160–167° | 40–41 km | Orange and white crane and terminal lights; Vincent Thomas Bridge (blue-lit) at 166.8° | [S: NOM], [C]; look [E] |
| Signal Hill / Long Beach | 150–156° | 38–40 km | Bright cluster | [S: NOM], [C] |
| Santa Catalina Island | 177–198° | 72–85 km | Mostly dark. The eastern half (Avalon) hides behind Palos Verdes. The western half (Two Harbors 189°, West End 197.5°) shows over open sea on very clear nights as a faint dark ridge. Mt Orizaba (639–648 m) sits at almost exactly 0° apparent elevation. | [S: ORIZ], [S: NOM], [C: earth curvature with refraction k = 0.13] |
| Ocean (Santa Monica Bay) | ~200–245° | 15–25 km to the shore | A black band beyond the coastal lights. Playa del Rey coast 205.5° / 17.5 km; Santa Monica Pier (lit Ferris wheel) 229° / 15.5 km. | [S: NOM], [C] |
| Point Dume / Malibu | 255° | 42 km | Usually hidden by the Santa Monica Mountains | [S: NOM]; visibility [E] |
| West: Santa Monica Mountains | 250–300° | 3–15 km | Dark ridges with scattered house lights; Getty Center at 255° / 9.9 km | [S: NOM]; look [E] |
| North-east: Hollywood Hills, Mt Lee | 50° | 5.8 km | Hollywood Sign (lit only on special occasions); ridge at +2.7° | [S: NOM], [C] |
| Mt Wilson antenna farm | 64.5° | 31.9 km | Red blinking tower lights at +2.6°, if not hidden by the nearer ridge | [S: NOM], [C]; visibility [E] |

### 4.9 Night atmosphere

- **Marine layer**: common at night from May to July ("May Gray / June Gloom"). The cloud base is often ~300–600 m, so the house at 240 m can sit just below a low, city-lit overcast that glows orange-white. On some nights low stratus or fog fills the basin below the house. **[E: general southern-California climatology; no measured figure gathered]**
- **Visibility**: typical clear-ish nights 15–30 km, so Downtown is sharp and Palos Verdes faint. Very clear nights after rain or Santa Ana winds: 60–100 km, with Catalina visible. Hazy summer nights: 8–12 km. **[E]**
- **Haze model**: exponential fog with density tuned for ~20 km visibility; mostly white-grey haze in the lowest ~500 m; extra glow scattering near the horizon. **[E]**
- **Sky glow colour**: LED era, neutral to pale grey-white with a slight warm cast near the horizon. HPS era (1975–2015), orange-pink. 1960, a weaker blue-green-white glow. Brightest toward Downtown (ESE) and over the basin; darkest toward the sea and up high. **[E: follows the lamp types in 4.4]**
- **Sky brightness**: Bortle class 8–9 (inner city). Only the brightest stars and planets show. **[E]**

### 4.10 Moon and stars low over the basin looking south

From latitude 34.1° N, a star of declination δ reaches at most 55.9° + δ above the southern horizon. **[C]**

| Object | Highest altitude due south | When it is high in the evening | Tag |
|---|---|---|---|
| Sirius | 39° | Winter evenings | [C] |
| Orion's belt | ~55° | Winter evenings | [C] |
| Antares (Scorpius) | 29.5° | Summer evenings (low, red, over the harbour direction) | [C] |
| Spica | 45° | Spring evenings | [C] |
| Fomalhaut | 26° | Autumn evenings | [C] |
| Canopus | 3.2° | Winter; almost always lost in the haze | [C] |
| Alpha Centauri | never rises | – | [C] |
| Moon | up to ~79° (summer full moon low, ~30°; winter full moon high) | Full moon rises in the east-south-east, crosses the south around midnight | [C] |

On May 9, 1960 at 22:00 PDT: Spica was 42° up at 158°; Antares 5° up at 127° (rising); the near-full Moon 38° up at 142°. **[C: same low-precision method as section 3]**

---

## 5. Landmark targets (compact table)

Bearing is degrees true from the house. Distance is from the house. X/Z are in the house frame (X = east, Z = south, metres). Top elevation = ground elevation + building height; for downtown and Century City the ground figure is my estimate, the building heights are sourced.

| Name | Bearing | Dist (km) | X (m) | Z (m) | Height / elevation | At night | Tags |
|---|---|---|---|---|---|---|---|
| Sunset Blvd crossing (below) | 180.0 | 0.43 | 0 | 441 | 119 m asl | Very bright strip, signs, car streams | OSM-roads, USGS |
| Sunset Tower Hotel | 196.5 | 0.63 | −180 | 605 | 59 m (1931 figure) on ~118 m ground | Lit Art Deco tower, lower right of Shulman's frame | ST, NOM |
| Pacific Design Center | 209.2 | 2.31 | −1,128 | 2,016 | ~40–50 m | Blue / green / red glass volumes | NOM; height [E] |
| Beverly Center | 192.8 | 2.92 | −646 | 2,847 | ~40 m box | Large dark box with signs | NOM; height [E] |
| Cedars-Sinai | 199.7 | 2.99 | −1,007 | 2,817 | ~50 m | Cluster of lit windows | NOM; height [E] |
| LACMA / Miracle Mile | 165.8 | 4.21 | 1,035 | 4,085 | towers to ~130 m | Wilshire chain of towers; museum lights | NOM; height [E] |
| Century Plaza Towers | 220.4 | 6.12 | −3,964 | 4,664 | 174 m (+~80 m ground) | Twin lit triangular towers; top at +0.1° | TALL, NOM |
| Fox Plaza | 218.3 | 6.41 | −3,975 | 5,034 | 150 m | Lit tower | TALL, NOM |
| Westwood Wilshire corridor | 235.5 | 8.15 | −6,715 | 4,611 | ~100–120 m | Line of condo towers | NOM; height [E] |
| Koreatown (Wilshire/Western) | 127.4 | 7.10 | 5,640 | 4,311 | up to 138 m | Mid-rise cluster on Wilshire | NOM, TALL |
| Wilshire Grand Center | 118.9 | 11.57 | 10,123 | 5,593 | 335 m (+~90 m ground) | Tallest; lit crown and spire, top at +0.9° | TALL, NOM |
| U.S. Bank Tower | 117.2 | 12.00 | 10,673 | 5,492 | 310 m | Lit glass crown | TALL, NOM |
| LA City Hall | 113.9 | 12.83 | 11,733 | 5,199 | 138 m | Floodlit tower; the only tall building in 1960 | TALL, NOM |
| Capitol Records | 86.0 | 4.05 | 4,039 | −285 | 46 m | Round tower, red rooftop beacon; may be hidden | NOM; visibility [E] |
| Hollywood Sign / Mt Lee | 50.2 | 5.82 | 4,472 | −3,725 | ridge ~520 m | Dark ridge, +2.7° | NOM; elevation [E] |
| Griffith Observatory | 73.1 | 6.73 | 6,441 | −1,962 | ~350 m site | Small lit white domes, +0.9° | NOM; elevation [E] |
| Mount Wilson | 64.6 | 31.89 | 28,795 | −13,694 | 1,740 m | Red blinking antenna lights | NOM; elevation [E] |
| Getty Center | 255.4 | 9.90 | −9,581 | 2,502 | ~270 m site | Pale lit hilltop complex | NOM; elevation [E] |
| Baldwin Hills | 186.8 | 9.38 | −1,115 | 9,318 | 130–156 m | Dark patch in the lights | NOM, USGS |
| SoFi Stadium | 170.0 | 16.58 | 2,875 | 16,331 | ~60 m roof | Large glowing roof | NOM; height [E] |
| LAX | 191.4 | 17.93 | −3,537 | 17,576 | 38 m | Blue taxiway, white runway lights; aircraft lights | NOM, AIRNAV |
| Santa Monica Pier | 229.1 | 15.53 | −11,734 | 10,172 | sea level | Coloured Ferris wheel at the coast | NOM |
| Palos Verdes (San Pedro Hill) | 175.4 | 39.49 | 3,142 | 39,366 | ~450 m | Dark ridge, sparse lights, +0.15° | NOM; elevation [E] |
| Point Vicente | 185.4 | 39.99 | −3,748 | 39,811 | ~40 m | Lighthouse flash at the end of the peninsula | NOM; elevation [E] |
| Vincent Thomas Bridge | 166.8 | 40.02 | 9,114 | 38,965 | ~110 m towers | Blue-lit suspension bridge | NOM; height [E] |
| Port of Long Beach | 159.8 | 41.03 | 14,185 | 38,499 | – | Orange/white terminal lights, cranes | NOM |
| Signal Hill | 150.4 | 37.75 | 18,644 | 32,824 | ~110 m | Bright hill cluster | NOM; elevation [E] |
| Catalina, Mt Orizaba | 183.4 | 79.47 | −4,696 | 79,336 | 639–648 m | Dark ridge at ~0°, mostly hidden | ORIZ, NOM |
| Catalina, West End | 197.5 | 72.44 | −21,726 | 69,102 | ~300–400 m | Faint ridge over the sea, clear nights only | NOM; elevation [E] |
| Avalon | 177.3 | 84.27 | 3,969 | 84,176 | – | Hidden behind Palos Verdes | NOM, [C] |
| Point Dume | 254.7 | 41.73 | −40,262 | 10,982 | – | Usually hidden | NOM |

---

## 6. Sources

Primary sources about the house:

- **AA60**: *Arts & Architecture*, June 1960, "Case Study House No. 22", pp. 14–21 (text, captions, photos by Julius Shulman, plan with north arrow and scale). https://www.usmodernist.org/AA/AA-1960-06.pdf
- **AA59a**: *Arts & Architecture*, May 1959, project presentation (plan, rendering, "240 degrees" text). https://artsandarchitecture.com/wp-content/uploads/2026/04/1959_05.pdf
- **AA59b**: *Arts & Architecture*, October 1959, construction progress report ("12" BMS 16.4#" beams, "4" H columns", piers set back 5–7 ft). https://artsandarchitecture.com/wp-content/uploads/2026/04/1959_10.pdf
- **NRHP**: National Register of Historic Places nomination, Case Study House #22, ref. 13000519 (2013), with the lat/long and photo captions. https://npgallery.nps.gov/GetAsset/21b55ed9-5129-4f45-aef5-3067e3e9f11d
- **SH**: Stahl House official site. https://stahlhouse.com/ and https://stahlhouse.com/julius-shulman/
- **DOCO**: Docomomo US register entry (lot and area figures, from a search excerpt). https://docomomo-us.org/register/case-study-house-no-22

Secondary sources about the house and the photo:

- **WP**: Wikipedia, "Stahl House". https://en.wikipedia.org/wiki/Stahl_House
- **USC**: *Ghost Metropolis* (USC Scalar), "Case Study #22": names of the women, assistant with strobe and globe switch, "looked south", 7.5 minutes. https://scalar.usc.edu/works/ghost-metropolis/case-study-22
- **AR**: *Architectural Record*, "Framing the Image" (4×5 camera, 7.5 minutes, flash, reflected orb). https://www.architecturalrecord.com/articles/11249-framing-the-image
- **AR review**: *Architectural Record*, review of the Stahl House book. https://www.architecturalrecord.com/articles/15594-review-of-the-stahl-house-case-study-house-22-the-making-of-a-modernist-icon
- **FS**: Fstoppers, on Shulman's technique (flash reflection hidden behind a beam). https://fstoppers.com/film/incredible-history-and-craftsmanship-behind-architectures-most-famous-photographs-821
- **LACMA**: print record. https://collections.lacma.org/object/133059

Geography and city:

- **OSM**: OpenStreetMap, house outline (LA County building import, tags `ele=242.7`, `height=8.6`) https://www.openstreetmap.org/way/370657569 and pool https://www.openstreetmap.org/way/370657568
- **OSM-roads**: OpenStreetMap road geometry, queried on 2026-12-03 through the Overpass API (mirror https://maps.mail.ru/osm/tools/overpass/api/interpreter). Crossings were calculated along the house's longitude and along lat 34.0748 and 34.076. https://www.openstreetmap.org
- **NOM**: OpenStreetMap Nominatim geocoder, landmark coordinates. https://nominatim.openstreetmap.org/
- **USGS**: USGS Elevation Point Query Service (3DEP, 1 m). Example: https://epqs.nationalmap.gov/v1/json?x=-118.37015&y=34.10045&units=Meters&wkid=4326 (the other points use the same URL with their own x/y)
- **TALL**: Wikipedia, "List of tallest buildings in Los Angeles". https://en.wikipedia.org/wiki/List_of_tallest_buildings_in_Los_Angeles
- **ST**: Sunset Tower: Water and Power Associates (1931 LA Times, 15 storeys / 195 ft) https://waterandpower.org/Museum2/Sunset_Tower.html ; CTBUH Skyscraper Center (88 m) https://www.skyscrapercenter.com/building/sunset-tower-hotel/31295
- **ORIZ**: Wikipedia, "Mount Orizaba" (Catalina). https://en.wikipedia.org/wiki/Mount_Orizaba
- **AIRNAV**: AirNav, KLAX runway data (263° true). https://www.airnav.com/airport/KLAX
- **LAWA**: Los Angeles World Airports, noise management / Over-Ocean Operations (from a search excerpt). https://lawa.org/lawa-environment/noise-management/lawa-noise-management-lax/efforts-to-reduce-or-limit-aircraft-noise-at-lax

Street lighting:

- **ARCHM**: *Architect* magazine, "Los Angeles: Farewell to Film Noir Sepia" (4000 K, HPS ~95 %, 165,000 converted). https://www.architectmagazine.com/?p=333608
- **LALIGHTS**: City of LA Bureau of Street Lighting, history page (incandescent → mercury 1950s–60s → HPS 1970s). Seen only as a search excerpt; the page returned 403 to direct fetch. https://lights.lacity.gov/about/history
- **LACO**: LA County Public Works, LED streetlight conversion (2700 K; search excerpt). https://pw.lacounty.gov/projects/led-streetlight-conversion/
- **LACO-G**: LA County streetlight design guidelines (staggered / one-side layouts). https://pw.lacounty.gov/tnl/streetlights/docs/guidelines.pdf
- **HIST-US**: Wikipedia, "History of street lighting in the United States" (1964 mix; search excerpt). https://en.wikipedia.org/wiki/History_of_street_lighting_in_the_United_States

---

## Notes on method and open gaps

- **Plan dimensions** come from scaling the 1960 published plan (AA60 p.17; the same plan is in AA59a p.15). I calibrated with the 20-ft bay (≈13.7 px per ft on the scan), and the scale bar agrees. Expect ±0.3 m on any edge. The LA County roof outline in OSM agrees within 0.3 m on the roof and ~1 m on the pool.
- **Camera solve**: in the AA60 night photo (1,490 px wide on my crop), the horizon sits at the frame centre. The Sunset Tower base lies 225 px below the horizon and 475 px right of centre. Its known depression (11.1°) gives a focal length of ~1,148 px, hence 66° horizontal field of view, and its bearing offset (22.5°) gives a heading of ~174–176°. The 20-ft south glass spans 600 px, so it is 11.7 m from the camera. The glass bottom lies 140 px below the horizon, so the camera is 1.43 m above the floor.
- **Not found / estimated**: ceiling height; glass panel width; globe size, count per room and hanging height (only "three" is sourced); paving pattern; today's paint colours; pool light details; West Hollywood's LED colour temperature; street-light spacing; marine-layer and visibility figures. The pool size conflicts (Wikipedia 20 × 26 ft vs ~38 × 24 ft overall on the plan). Wikipedia's wing orientation is contradicted by the primary plan.
