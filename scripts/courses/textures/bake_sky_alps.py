# /// script
# requires-python = ">=3.10"
# dependencies = ["numpy", "pillow", "scipy"]
# ///
"""The Alps' morning sky (the Stelvio): bake_sky_hdr.py's clear sky and marched cumulus under the Stelvio's own sun
(`AlpsSun`), deeper blue for the height, small clouds round the valley and more of them over the pass to the south-west.

    uv run --script scripts/courses/textures/bake_sky_alps.py [--preview out.jpg]

Writes cj_sky_alp.hdrc, cj_skyenv_alp_*.jpg (CourseTextures) and cj_sky_horizon_alp.json beside this script.
"""
import dataclasses
import json
import math
import sys
import time
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import bake_materials as bm  # noqa: E402
import bake_sky_hdr as hs  # noqa: E402
from texlib import linear_to_srgb, save_rgb, smoothstep  # noqa: E402

bm.SUN_AZIMUTH_DEG, bm.SUN_ELEVATION_DEG = 125.0, 47.0       # AlpsSun (Swift)
hs.STYLE = dataclasses.replace(bm.RIVIERA, suffix="_alp", turbidity=2.3, blue=np.array([0.27, 0.49, 0.82], np.float32),
                               haze=np.array([0.72, 0.82, 0.92], np.float32), zenith_linear=0.27,
                               fog=np.array([0.60, 0.71, 0.83], np.float32))
hs.CLOUD_BASE_KM, hs.CLOUD_TOP_KM = 1.5, 2.6
hs.COVER_OFFSET[:] = [0.31, 0.62]


def cloudiness(nz, x, z):
    c = hs.tex(nz["cover"], x / hs.COVER_TILE_KM + hs.COVER_OFFSET[0], z / hs.COVER_TILE_KM + hs.COVER_OFFSET[1])
    r = np.hypot(x, z)
    towards = (-x * 0.75 + z * 0.66)                  # up the valley, to the south-west
    share = 0.22 + 0.24 * smoothstep(1.0, 9.0, towards)
    sun = bm.sun_vector()
    s2 = np.array([sun[0], sun[2]]) / math.hypot(sun[0], sun[2])
    reach = math.hypot(sun[0], sun[2]) / sun[1]
    along = np.clip(x * s2[0] + z * s2[1], hs.CLOUD_BASE_KM * reach * 0.6, hs.CLOUD_TOP_KM * reach * 1.1)
    share = share * smoothstep(0.9, 2.6, np.hypot(x - along * s2[0], z - along * s2[1])) * smoothstep(1.6, 4.0, r)
    thr = np.interp(100 - share * 100, np.arange(0, 100.5, 0.5), nz["levels"]).astype(np.float32)
    return smoothstep(thr, thr + 0.25, c)


hs.cloudiness = cloudiness


def main():
    t = time.time()
    nz, fit = hs.cloud_noise(377), hs.fit_horizon()
    if "--preview" in sys.argv:
        hs.preview(Path(sys.argv[-1]), nz, fit, 1200, 450)
        return
    n, faces, envs = 1024, [], []
    names = ["px", "nx", "py", "ny", "pz", "nz"]
    flip = np.array([1, 1, -1 if hs.STYLE.mirror_z else 1], np.float32)
    for k in range(6):
        d = bm.cube_dirs(k, n) * flip
        faces.append(hs.sky_hdr(d, nz, fit, aa=(2.0 / n, 3)))
        de = bm.cube_dirs(k, 96) * flip
        envs.append((hs.sky_env(de, nz, fit), de[..., 1] > 0))
        print(f"face {names[k]} {time.time() - t:.0f} s", flush=True)
    hs.save_hdr_cube(hs.OUT / "cj_sky_alp.hdrc", faces)
    gain = bm.ENV_IRRADIANCE / bm.up_irradiance([e for e, _ in envs])
    for k, (e, above) in enumerate(envs):
        e = np.clip(np.where(above[..., None], e * gain, e) / bm.SKY_ENV_SCALE, 0, 1)
        save_rgb(hs.OUT / f"cj_skyenv_alp_{names[k]}.jpg", linear_to_srgb(e), 90)
    fog = hs.fog_ratio()
    rec = dict(horizonBase=[round(float(x), 4) for x in fit["base"] * fog], horizonGlow=[round(float(x), 4) for x in fit["glow"] * fog],
               horizonPower=fit["power"], zenith=[round(float(x), 4) for x in hs.clear_sky_hdr(np.array([[0, 1, 0]], np.float32))[0]])
    (Path(__file__).resolve().parent / "cj_sky_horizon_alp.json").write_text(json.dumps(rec, indent=2) + "\n")
    print(json.dumps(rec), f"{time.time() - t:.0f} s")


if __name__ == "__main__":
    main()
