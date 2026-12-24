# /// script
# requires-python = ">=3.10"
# dependencies = ["numpy", "tifffile", "imagecodecs", "pyproj", "pillow", "scipy"]
# ///
"""Fetch (and cache) the open data the Stelvio course is baked from. See stelvio_build.py.

    uv run --script scripts/courses/stelvio_fetch.py [dtm] [dsm] [mid] [horizon] [osm] [ortho] [orthomid] [south]

Everything is cached under scripts/courses/.cache/stelvio/ and never fetched twice:
  * Provincia Autonoma di Bolzano - Alto Adige, LiDAR DTM and DSM 2.5 m (WCS, EPSG:25832, CC0)
  * the same province's 2023 orthophoto (WMS, CC BY 4.0)
  * Copernicus DEM GLO-30 (AWS open data) for the land beyond the province
  * OpenStreetMap (Overpass, ODbL) for the road, buildings, forest, water and glaciers
"""
from __future__ import annotations

import sys
import urllib.parse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from build_course import OVERPASS_ENDPOINTS, FetchError, cached_fetch, _overpass_ok  # noqa: E402

CACHE = Path(__file__).resolve().parent / ".cache" / "stelvio"
WCS = "https://geoservices9.civis.bz.it/geoserver/ows"
WMS = "https://geoservices.buergernetz.bz.it/mapproxy/p_bz-Orthoimagery/ows"
ORTHO = "Aerial-2023-RGB"
COPERNICUS = ("https://copernicus-dem-30m.s3.amazonaws.com/Copernicus_DSM_COG_10_N46_00_E010_00_DEM/"
              "Copernicus_DSM_COG_10_N46_00_E010_00_DEM.tif")
# UTM 32N boxes (west, south, east, north), metres.
FINE = (610000, 5152500, 623750, 5165000)   # 2.5 m, 1250 m tiles
MID = (605000, 5142500, 630000, 5170000)    # 10 m, 5 km tiles (province only)
SOUTH = (610000, 5145000, 625000, 5152500)  # the Ortler: 2.5 m land and 1 m photo, 1250 m tiles (stelvio_range.py)
TIFF = lambda b, h: b[:4] in (b"II*\x00", b"MM\x00*")
IMG = lambda b, h: b[:8] == b"\x89PNG\r\n\x1a\n" or b[:3] == b"\xff\xd8\xff"


def tiles(box, step):
    w, s, e, n = box
    for y in range(s, n, step):
        for x in range(w, e, step):
            yield x, y, min(x + step, e), min(y + step, n)


def coverage(cov, x0, y0, x1, y1, scale=None):
    name = f"{cov}_{x0}_{y0}_{x1}_{y1}{'' if scale is None else f'_x{scale}'}.tif"
    url = (f"{WCS}?service=WCS&version=2.0.1&request=GetCoverage&coverageId=p_bz-Elevation__{cov}&format=image/tiff"
           f"&subset=E({x0},{x1})&subset=N({y0},{y1})&geotiff:compression=DEFLATE")
    if scale:
        url += f"&scalefactor={scale}"
    try:
        cached_fetch(CACHE, name, url, validate=TIFF, tries=4)
    except FetchError as err:
        # Wholly outside the province: remembered as empty.
        (CACHE / (name + ".empty")).write_text(str(err)[:400])
    return name


def photo(x0, y0, x1, y1, mpp):
    name = f"ortho_{ORTHO}_{x0}_{y0}_{x1}_{y1}_{mpp}.jpg"
    q = urllib.parse.urlencode({"SERVICE": "WMS", "VERSION": "1.3.0", "REQUEST": "GetMap", "LAYERS": ORTHO,
                                "STYLES": "", "CRS": "EPSG:25832", "BBOX": f"{x0},{y0},{x1},{y1}",
                                "WIDTH": round((x1 - x0) / mpp), "HEIGHT": round((y1 - y0) / mpp),
                                "FORMAT": "image/jpeg"})
    cached_fetch(CACHE, name, f"{WMS}?{q}", validate=IMG, tries=5)
    return name


def overpass(name, query):
    for ep in OVERPASS_ENDPOINTS:
        try:
            return cached_fetch(CACHE, name, ep, data=urllib.parse.urlencode({"data": query}).encode(),
                                validate=_overpass_ok, tries=5)
        except FetchError as err:
            print("  ", ep, "gave up:", str(err)[:100])
    raise SystemExit("every Overpass endpoint failed")


def main(what):
    CACHE.mkdir(parents=True, exist_ok=True)
    run = lambda jobs: list(ThreadPoolExecutor(3).map(lambda j: j[0](*j[1:]), jobs))
    if "dtm" in what:
        run([(coverage, "DigitalTerrainModel-2.5m", *t) for t in tiles(FINE, 1250)])
    if "dsm" in what:
        run([(coverage, "DigitalElevationModel-2.5m", *t) for t in tiles(FINE, 1250)])
    if "mid" in what:
        run([(coverage, "DigitalElevationModel-2.5m", *t, 0.25) for t in tiles(MID, 5000)])
    if "horizon" in what:
        cached_fetch(CACHE, "copernicus_glo30_N46_E010.tif", COPERNICUS, validate=TIFF)
    if "osm" in what:
        overpass("osm_context.json", """[out:json][timeout:120];(
          way["building"](46.515,10.42,46.635,10.62);
          way["natural"~"glacier|wood|scree|bare_rock|water|scrub"](46.48,10.40,46.64,10.64);
          relation["natural"~"glacier|wood|scree|bare_rock|water|scrub"](46.48,10.40,46.64,10.64);
          way["landuse"~"forest|meadow|orchard|farmland|residential|grass"](46.51,10.42,46.64,10.62);
          relation["landuse"~"forest|meadow|orchard|farmland"](46.51,10.42,46.64,10.62);
          way["waterway"~"river|stream"](46.51,10.42,46.64,10.62);
          way["highway"](46.51,10.42,46.635,10.62);
          way["barrier"~"wall|retaining_wall|guard_rail|fence"](46.51,10.42,46.635,10.62);
          node["traffic_sign"](46.51,10.42,46.635,10.62);
          node["ref"]["highway"](46.51,10.42,46.635,10.62);
          node["natural"="peak"](46.45,10.38,46.68,10.72);
          node["tourism"](46.51,10.42,46.635,10.62);
        );out body geom;""")
    if "ortho" in what:
        import json
        jobs = [tuple(t) for t in json.loads((CACHE / "ortho_tiles.json").read_text())]
        run([(photo, *t, 0.4) for t in jobs])
    if "orthomid" in what:
        run([(photo, *t, 2.5) for t in tiles(MID, 2500)])
    if "south" in what:
        run([(coverage, "DigitalTerrainModel-2.5m", *t) for t in tiles(SOUTH, 1250)] + [(photo, *t, 1.0) for t in tiles(SOUTH, 1250)])
    print("fetched:", ", ".join(what), "-", sum(f.stat().st_size for f in CACHE.iterdir()) // 1_000_000, "MB cached")


if __name__ == "__main__":
    main(sys.argv[1:] or ["dtm", "dsm", "mid", "horizon", "osm"])
