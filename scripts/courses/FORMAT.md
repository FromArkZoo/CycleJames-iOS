# Course data format (v1)

Baked course data for the 3D climb simulator. One folder per course under
`CycleJames/Resources/Courses/<course-id>/`, produced by the pipeline in
`scripts/courses/` from open data. The app only reads these files; it never
calls a map or elevation service at runtime. That folder is copied into the
app as a folder reference, so everything in it ships: inputs only the
pipeline needs live in `scripts/courses/pipeline/<course-id>/` instead (see
[Pipeline-only data](#pipeline-only-data)).

## Frames and units

- **Horizontal CRS:** one projected CRS per course, in metres: Belgian
  Lambert 72 (EPSG:31370) for the Flemish bergs, RDN2008 / UTM zone 32N with
  east, north axes (EPSG:7791) for the Poggio, ETRS89 / UTM zone 32N
  (EPSG:25832) for the Stelvio. `course.json → origin` names it
  (`origin.crs`; Lambert 72 when absent). Every file stores *local*
  coordinates: `east = E − origin E`, `north = N − origin N`, where the origin
  is `origin.lambert72` or `origin.projected`.
- **Vertical:** metres above the course's own datum: TAW/DNG (the native datum
  of DHM Vlaanderen) for the Flemish bergs, the Italian orthometric datum
  (Genova 1942 tide gauge) for the Poggio, where mean sea level is 0 m.
- **App mapping (SceneKit, right-handed, y up):** `x = east`, `y = elevation`,
  `z = −north`.
- **Raster layout:** row-major, row 0 is the **north** edge, column 0 the **west**
  edge. `originEast/originNorth` of a raster is the **north-west corner** of
  cell (0,0) in local coordinates. Cell (r,c) centre =
  `(originEast + (c + 0.5)·cellM, originNorth − (r + 0.5)·cellM)`.
- **Raster encoding `u16le_cm`:** little-endian `UInt16`,
  `value_m = baseM + raw / 100` (655.34 m of range above `baseM`);
  `raw == 65535` means no data. **`u16le_dm`** is the same with
  `raw / 10` (6553.4 m), for `terrain.horizon`'s mountains.
- **The sea** (a coastal course, `course.json → sea`): every terrain raster
  holds `sea.levelM − 1` m over it, so the app's water plane at `levelM`
  covers it; the canopy is 0 there. No raster has nodata on such a course.
- **Direction of travel:** the route always runs in the direction it is raced
  (uphill for the Koppenberg, the Oude Kwaremont, the Paterberg, the Muur
  van Geraardsbergen, the Molenberg, the Taaienberg and the Poggio di
  Sanremo, which then turns sharp left into the descent; the Stelvio from
  Prato to the pass).

## `course.json`

```jsonc
{
  "schemaVersion": 1,
  "id": "koppenberg",
  "name": "Koppenberg",
  "region": "Melden, Oudenaarde · Flemish Ardennes",
  // Flemish bergs: { "lambert72": [E, N], "wgs84": [lat, lon] }; elsewhere the CRS is named:
  "origin": { "crs": "EPSG:7791", "projected": [E, N], "wgs84": [lat, lon] },
  "attribution": ["© OpenStreetMap contributors (ODbL)", "…"],
  "sources": [{ "name": "…", "url": "…", "retrieved": "YYYY-MM-DD", "notes": "…" }],

  // The timed climb, as distances along the route (metres).
  "climb": { "startS": 312.0, "endS": 912.0 },

  "stats": {
    "totalLengthM": 0, "climbLengthM": 0, "climbGainM": 0,
    "climbAvgGradePct": 0,
    "climbMaxGradePct10m": 0, "climbMaxGradePct25m": 0, "climbMaxGradePct50m": 0,
    "startElevationM": 0, "summitElevationM": 0,
    // Consecutive 100 m slices of the climb. fromS/toS are distances along the
    // route (same frame as climb.startS/endS), not relative to the climb start;
    // the first slice starts at climb.startS and the last one may be shorter.
    "per100m": [{ "fromS": 312.0, "toS": 412.0, "avgGradePct": 0 }]
  },

  // Resampled centreline at a fixed spacing; all arrays have the same length.
  "route": {
    "spacingM": 1.0,
    "s": [],          // distance along route, metres, starts at 0
    "east": [],       // local metres
    "north": [],      // local metres
    "elev": [],       // smoothed road-surface elevation, metres (the course's vertical datum)
    "gradePct": [],   // d(elev)/ds × 100 from the smoothed curve
    "widthM": [],     // carriageway width
    "surface": []     // index into "surfaces"
    // east/north follow the OSM ways, moved onto the sunken-lane floor (DTM
    // trough fit, the Koppenberg) or onto the middle of the surveyed
    // carriageway (GRB WGO edges, every other berg). widthM is narrowed to the clear floor where a bank rises inside
    // a lane of at most 5 m nominal (never below 2.5 m), and a cobbled one to
    // max_cobbled_width_m where the course sets it (the Muur's Markt: the
    // app's far sett map spans 5.6 m). elev is carried straight across
    // bridges (the Muur's over the Dender, the Molenberg's over the beek by
    // the mill), where the DTM is the water.
    // The Poggio's centreline is moved onto the middle of the surveyed
    // carriageway of the Carta Tecnica Regionale (its road-area polygons),
    // except where it is smoothed on purpose: the fork off the Via Aurelia
    // (OSM's 8 m sideways step) and the summit hairpin's racing line. Its
    // widthM is widened at both (9 m, 11 m), and its carriageway is laid
    // level across in terrain.near (the 1 m DTM blurs the walls at its
    // edges), so elev equals the terrain under the road.
  },
  // "concrete" is appended only when the route has some (the Paterberg's exit
  // along the concrete-plate Stooktestraat); the app draws it as pale slabs and
  // rides it like asphalt.
  "surfaces": ["asphalt", "cobbles"],

  // Rolling-resistance coefficient per surface (sent to the trainer, used by physics).
  "surfaceCrr": { "asphalt": 0.0040, "cobbles": 0.0090 },   // + "concrete": 0.0045 when listed

  "landmarks": [{ "s": 0, "kind": "climbStart|summit|steepest|junction|village|note", "name": "…" }],

  "terrain": {
    "near": { "file": "terrain_near.u16", "encoding": "u16le_cm", "baseM": 0,
              "originEast": 0, "originNorth": 0, "cellM": 1.0, "cols": 0, "rows": 0 },
    // 5 km square centred on the origin; on the Poggio the near DTM is
    // block-averaged into it inside terrain.near's footprint.
    "far":  { "file": "terrain_far.u16",  "encoding": "u16le_cm", "baseM": 0,
              "originEast": 0, "originNorth": 0, "cellM": 10.0, "cols": 0, "rows": 0 },
    // Optional: coarse land out to the skyline beyond "far" (the Poggio: a
    // 44 km square at 50 m centred on the origin, the Alpi Liguri and the
    // coast to Bordighera and Capo Berta). Absent for the Flemish bergs.
    "horizon": { "file": "terrain_horizon.u16", "encoding": "u16le_dm", "baseM": 0,
                 "originEast": -22000, "originNorth": 22000, "cellM": 50.0, "cols": 880, "rows": 880 }
  },
  // Canopy/object height above ground (DSM − DTM), same grid as terrain.near.
  "canopy": { "file": "canopy_near.u16", "encoding": "u16le_cm", "baseM": 0,
              "originEast": 0, "originNorth": 0, "cellM": 1.0, "cols": 0, "rows": 0 },
  // Aerial photo over terrain.near (optional). The app drapes the baked
  // CourseTextures/<id>_ortho_ground.jpg over this footprint. "file" is the
  // raw photo, which stays in scripts/courses/pipeline/<id>/ (not shipped);
  // the app falls back to it only if it is in this folder.
  "ortho": { "file": "ortho_near.jpg", "originEast": 0, "originNorth": 0,
             "widthM": 0, "heightM": 0, "pixelsWide": 0, "pixelsHigh": 0,
             "capturedSeason": "summer|winter", "capturedYear": 0 },
  "scenery": "scenery.json",
  // Optional, a coastal course only (the Poggio): mean sea level in the
  // course's vertical datum (see "The sea" above).
  "sea": { "levelM": 0.0 }
}
```

The Poggio's far land also has its own aerial photo,
`CycleJames/Resources/CourseTextures/poggio_ortho_far.jpg`: AGEA's 2022
ortho from Regione Liguria's WMS, north up, exactly over `terrain.far`'s
footprint at 2.5 m/px (2000 × 2000 px), where the Flemish bergs use the
generic `cj_farfields`.

Attribution lines are shown on the course page. Lines naming
"OpenStreetMap" link to openstreetmap.org/copyright and lines naming
"Modellicentie Gratis Hergebruik" link to that licence
(`CourseLicence` in `CourseDetailView.swift`); keep those names in the text.
The Poggio's Italian sources (Regione Liguria, INGV and AGEA's 2022 ortho) are
CC BY 4.0 and say so in their lines. That licence also asks for a note of any
changes, so the ortho's line says how the photo was changed; keep it in step
with what `textures/bake_course_maps.py` does to the photo.

## `scenery.json`

```jsonc
{
  "schemaVersion": 1,
  "buildings": [{ "ring": [[e, n], …], "heightM": 7.5,
                  "roofShape": "gabled|hipped|flat|unknown|sawtooth|tunnel",
                  "kind": "house|farm|barn|church|chapel|other|greenhouse|cistern", "groundElevM": 0,
                  "eavesM": 6.1, "levels": 2 }],          // eavesM, levels: optional (the Poggio's CTR)
  "trees":     [{ "e": 0, "n": 0, "heightM": 12.0, "crownRadiusM": 3.5,
                  "kind": "deciduous|conifer|pine|umbrellaPine|cypress|palm|fanPalm|olive|araucaria" }],
  "shrubs":    [{ "e": 0, "n": 0, "heightM": 1.8, "radiusM": 0.9 }],
  "landuse":   [{ "kind": "farmland|meadow|forest|residential|orchard|scrub|grass|greenhouse|olive|terraces|garden",
                  "ring": [[e, n], …] }],
  "roads":     [{ "name": "…", "widthM": 3.5, "surface": "asphalt|cobbles|gravel|unpaved",
                  "points": [[e, n], …] }],      // side roads near the route, not the route itself,
                                                  // at grade only (no tunnels or raised decks; see below)
  "fences":    [{ "kind": "fence|wall|hedge", "points": [[e, n], …] }],
  "water":     [{ "kind": "stream|pond", "points": [[e, n], …], "closed": false }],
  // Optional (the Poggio only): walls from a regional map with their surveyed crests.
  "walls":     [{ "kind": "retaining|terrace|masonry|parapet|fence", "points": [[e, n, crestElevM], …],
                  "heightM": 1.6 }]
}
```

All rings are closed implicitly (do not repeat the first point) and wound
counter-clockwise in (east, north).

- `heightM` is a building's top above `groundElevM` (its ridge, or a flat
  roof's parapet); `groundElevM` is the lowest ground in the footprint.
  `eavesM`, where present, is the eaves' height above `groundElevM` (the
  Poggio: the Liguria CTR's surveyed eaves, Z − ground), `levels` an estimate
  of the storeys from it.
- No footprint reaches the ride's carriageway. On the Poggio every ring
  stops at least 0.3 m outside it (the route's `widthM`, both legs of each
  hairpin and of the summit loop): the CTR's footprints overlap its own road
  area by up to half a metre, so the part in the band is pulled back along
  the edge. Mapped greenhouses and buildings the summer 2022 photo and the
  2024 ride show gone are left out.
- Greenhouses (`kind` "greenhouse") are `roofShape` "sawtooth" (multi-span
  glass, Venlo) or "tunnel" (plastic film); `heightM` is the ridge, ~3–6 m.
  A mapped greenhouse that falls more than 2.5 m across its footprint (one
  CTR polygon over several terraces) is written as strips across the fall,
  2 m of it each, every strip its own entry with its own `groundElevM` and a
  ridge at least 2.6 m over its highest ground (`heightM` up to 7 m); strips
  have no `eavesM`.
  A "cistern" is a round irrigation tank (the CTR's Cisterna, Vasca); its
  `heightM` is its rim or, for a tower, its top.
- Tree `kind` is optional: absent where the data cannot tell, so the app
  picks a form from the crown's shape, the landuse and its planting zones.
  The Flemish bergs write "deciduous" everywhere.
- `walls[].points` carry the crest's elevation (same datum as the terrain)
  at every vertex; `heightM` is the wall's typical height, the median of the
  crest over the lower side (retaining walls, terraces) or the higher side
  (free-standing walls) along it. "terrace" is an agricultural dry-stone
  terrace (fasce); "parapet" a masonry wall at the road's edge standing
  0.3–1.4 m over it.
- `roads` are draped on the terrain, so only ways at grade are listed. On
  the Poggio ways in a tunnel, under cover or below ground (OSM `tunnel`,
  `covered`, `layer` < 0: the Aurelia Bis under the summit loop, the coast
  cycleway in the old railway tunnels) are left out, and so are viaducts and
  other bridges whose deck stands >= 2.5 m over the DTM in the LiDAR DSM.
  The Flemish files keep every OSM way as before.
- Landuse "greenhouse" is greenhouse horticulture, "olive" an olive grove,
  "terraces" a terraced slope, "garden" a garden. The app takes the first
  polygon that holds a point, so the Poggio lists the specific kinds first
  and its derived gardens ("residential") and terraced slopes last.
- Optional fields and kinds an older build does not know are ignored by the
  app; every Flemish scenery.json is unchanged by them.

## The alpine world

A course whose `course.json` has an `alps` object (the Stelvio) is too long and too high to load whole: it is
streamed round the rider from the files below (`CycleJames/Courses/Scene/Alps/`), and has none of the ortho,
splat, canopy or height-map files the other courses have. `terrain.near`, `.far` and `.horizon` are as
elsewhere, 10, 25 and 100 m a cell; the near one has the forest's canopy on it, so it is not the ground
under trees. `scenery.json` holds only the houses near the road, for the camera to keep out of.

Tiles are squares of `alps.tileM` (320 m): tile (i, j) runs from `i * tileM` east and `j * tileM` north, local.
Numbers are little-endian. "Deflated" is raw deflate (zlib's -15).

- **`alps.corridor`** `CJAC`, u32 length, then deflated: `CJAC`, u32 version, u32 n (stations, a metre apart, as
  `route`); n x u8 structure (0 ground, 1 bridge, 2 gallery or tunnel); n x 2 sides (left, right) of 16 bytes:
  u8 verge width dm, u8 edge (0 none, 1 crenellated parapet, 2 rail, 3 wall), u8 height of the wall holding the
  bank above, dm, u8 pad, i16 foot of the road's own retaining wall, cm (negative), 5 x i16 ground over the road, cm,
  at 0.15, 0.35, 0.6, 0.8 and 1 of the verge.
- **`alps.tiles`** the land within reach of the road. `CJAT`, u32 version, u32 count; per tile i16 i, i16 j, u16
  points a side (one cell of border all round), u16 cell dm (25 near the road, 50 beyond), f32 base, u32 offset,
  u32 length; then deflated blobs of five byte planes: the height in cm over the base (second differences,
  zig-zag, low, middle and high bytes), how far the drawn land is sunk, dm, and how far under the road's own
  meshes the point is, 0-255. The app cuts the land along the verges' edges itself (`AlpsGround.stitch`).
- **`alps.trees`** `CJAF`, u32 version, u32 count; per tile i16 i, i16 j, f32 base, u32 trees, u32 offset, u32
  length; deflated records: u16 x and z from the north-west corner, 5 mm, u16 y over the base, cm, u8 height in
  sixths of a metre, u8 species (0 spruce, 1 larch, 2 Arolla pine, 3 broadleaf, 4 dwarf pine) + 8 x seed.
- **`alps.buildings`** `CJAB`, u32 version (2), u32 count, u32 names of inns, each u8 length and
  UTF-8 (their walls bear them, by number); per tile i16 i, i16 j, u16 a bit for each of its 4 x 4
  squares of 80 m that has a house in it (by rows from the north-west), u32 houses, u32 faces, u32 pieces, u32 offset,
  u32 length; deflated: 22 bytes a house, then all faces and all pieces, house after house, both as byte planes of
  the difference from the record before. A house: 3 x f32 where it stands, from the tile's north-west corner (y over
  the sea), u8 its square, u8 pad, 3 x u16 faces (always drawn; from afar only; close by only), u16 pieces (close by
  only). A face, 56 bytes: 4 corners of 3 x i16, 2.5 mm; 4 x 2 x i16, 5 mm, what its uv differs by from metres along
  and up it; 4 x u8 height over the ground (+1 m) and 4 x u8 how far under eaves or balcony, 5 cm; these stand as
  steps between the corners (first, second - first, third - second, fourth - first - third + second). Then u16 kind
  (`AlpsHouses.Kind`) + 32 x scan (`bake_houses.py`'s order) + 512 x a number of its own; 3 x u8 colour as a square
  root; u8 and u16 of the kind's own (`AlpsShaders.houseSurface`: a window's size, frame and panes, say). A piece,
  34 bytes: i16 start, whole length and the step to the last of a row, 2.5 mm, i8 its side, u8 light, u16 width and
  height, mm, u8 how many, u8 form (`AlpsJoiner.Form`; + 16: open ended), then kind, colour and own figure as above.
- **`alps.photoDir`** a HEIC a tile, with `photoGutterPx` of its neighbours round it. `photoFar` is a
  single ASTC picture (`CJAM`, u32 width, height, levels) of the wider land.
- **`alps.range`** the mountains wherever the road sees them, from half a kilometre away (`AlpsRange`, `stelvio_range.py`).
  `file`: `CJAR`, u32 version, u32 squares, u32 pictures; per square of 1280 m i16 i, i16 j, f32 base, u32 points, u32
  offset, u32 length, 4 x u16 the picture of each quarter (north-west, north-east, south-west, south-east); per picture i16
  i, i16 j of its south-west corner in units of 640 m, u16 size in the same; then deflated blobs: 257 x 257 x u8 from the
  north-west, 0 no point, 1 a point for near by, 2 for afar as well, 5 m apart, then the points' heights in 5 cm over the
  base (differences in row order, zig-zag, low, middle and high bytes). The points alone say what the triangles are: a
  square of 320 m is two right-angled ones, its diagonal from north-west to south-east where row + column is even and the
  other way where odd, each halved while there is a point at the middle of its long side.
  `look`, `lie`, `light`: one layer a picture, `CJAY`, u32 kind (0 ASTC 4 x 4 sRGB, 1 EAC RG11), u32 points a side, u32
  layers, u32 levels, then each level's layers in turn; 256 points of its own ground and a rim of 8 of its neighbours'.
  `look` is the ground's colour without light or snow, and in alpha 1 - 0.8 x how readily snow lies there (0.5: its edge);
  `lie` the normal's east and south parts, halved, about 0.5; `light`, at half the size, the share of the sun (it never
  moves) and of the sky.
- **`alps.sky`** u8 on `terrain.near`'s grid: the share of the sky each place sees.
- **`alps.cover`** `CJAV`, u32 version, then deflated, on the same grid: a plane of u8 for how readily snow lies (128 its
  edge, as in `alps.range`), and one for the share of the ground under trees.
- **`alps.hairpins`** the numbered tornanti: `s`, `side` (1 to the right) and the height on the sign.
- **`alps.onward`** the road past the end of the ride, a point a metre: drawn, never ridden, in no figure. **`alps.before`** the
  same before its start, in the direction ridden; its length is a whole number of 16 m.

Sun, cloud, snow on the ground, falling snow and how far one sees are all functions of altitude alone
(`AlpsWeather`, whose numbers the shaders take over), so nothing of the weather is baked.
Nor are the shadows: the app draws them, from the sun's side, into maps that lie still on the ground (`AlpsSunMap`).

Pipeline: `stelvio_fetch.py` (the province's 2.5 m DTM and DSM and its 2023 orthophoto, Copernicus GLO-30, OSM;
into `.cache/stelvio`), then `stelvio_build.py`, whose steps `range…` (`stelvio_range.py`) make the mountains. Rock, walls, ground, snow and tarmac come from CC0 photo scans:
`textures/fetch_scans.py` downloads those in `textures/scans.json` (author, page, licence and checksum of each) into
`.cache/scans`, and `textures/bake_scans.py` turns them into the app's textures. `textures/bake_road.py` does the
tarmac: 3 m of stones, old and newer, and strips of 32 m of road seen from above with its cracks, patches and rubber,
and the snow and slush the ploughs leave (`cj_road_*.astcz`; its header has what each channel holds). Where on the road
they lie, how old each stretch is, how wet and how white, the shader works out (`AlpsTarmac`); `road/stage.zsh` draws
the road alone on a Mac in seconds. `textures/bake_houses.py` does the houses' plaster, timber and roofs (as `texture2d_array`s: SceneKit takes eight textures a material), and
`stelvio_houses.py` builds the houses: outlines from OSM, heights and ridges from the DSM, roof colours from the
orthophoto, and windows, balconies and joinery made up after what is usual there. The plants are scans as well,
made by `textures/plants` in four steps: `parts.py` cuts twigs, leaves and tufts out of the scanned plants; `grow.py`
and `merge.py` grow boughs, trees and strips of meadow from them; `render.py` (Blender) photographs those from all
sides; and `cards.py` packs the photographs and builds the trees' meshes (`cj_alps_plants`, `cj_alps_far`,
`cj_alps_trees.bin`). `textures/bake_sky_alps.py` makes the sky.

The gradients come from the DTM under the carriageway, smoothed over 14 m
(sigma) with bridges, galleries and stray walls carried over.

## Pipeline-only data

`build_course.py` writes the raw aerial photo, `course.json → ortho.file`
(`ortho_near.jpg`), into `scripts/courses/pipeline/<course-id>/` rather than
the shipped folder: only `build_scenery.py` and
`textures/bake_course_maps.py` read it, and the app ships the baked
ground photo made from it instead. Pipeline scripts open `ortho.file` from
there and every other file named in `course.json` from the course folder.
