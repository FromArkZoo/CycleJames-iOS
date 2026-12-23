#!/usr/bin/env python3
"""Downloads the photo-scanned textures listed in scans.json into scripts/courses/.cache/scans/<asset>/ (not in git).

    python3 -I scripts/courses/textures/fetch_scans.py [asset ...]

Every asset there is CC0 (public domain); its page, author and licence are in the list. A file already there with the right
checksum is left alone; one whose checksum differs from the list is refused. Zips are unpacked picture by picture into the
asset's own folder: nothing else in them is written, and nothing from them is run. `bake_scans.py` makes the app's
textures from them.
"""
import hashlib
import io
import json
import subprocess
import sys
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
LIST = HERE / "scans.json"
CACHE = HERE.parent / ".cache" / "scans"
HOSTS = ("https://dl.polyhaven.org/", "https://ambientcg.com/get?file=")
PICTURES = (".jpg", ".png")


def fetch(url):
    if not url.startswith(HOSTS):
        raise SystemExit(f"not a known source: {url}")
    r = subprocess.run(["curl", "-sSfL", "-m", "300", "-A", "texture-fetch/1.0", url], capture_output=True)
    if r.returncode:
        raise SystemExit(f"{url}: {r.stderr.decode().strip()}")
    return r.stdout


def main():
    assets = json.loads(LIST.read_text())
    pick = set(sys.argv[1:])
    if pick - set(assets):
        raise SystemExit(f"not in scans.json: {', '.join(sorted(pick - set(assets)))}")
    new = False
    for name, a in assets.items():
        if pick and name not in pick:
            continue
        if a["licence"] != "CC0":
            raise SystemExit(f"{name}: licence {a['licence']}")
        folder = CACHE / name
        folder.mkdir(parents=True, exist_ok=True)
        for f in a["files"]:
            out = folder / f["name"]
            if out.exists() and hashlib.sha256(out.read_bytes()).hexdigest() == f.get("sha256"):
                continue
            data = fetch(f["url"])
            sha = hashlib.sha256(data).hexdigest()
            if f.setdefault("sha256", sha) != sha:
                raise SystemExit(f"{name}/{f['name']}: the file at the source has changed (sha256 {sha})")
            f["bytes"] = len(data)
            new = True
            out.write_bytes(data)
            if f["name"].endswith(".zip"):
                with zipfile.ZipFile(io.BytesIO(data)) as z:
                    for i in z.infolist():
                        short = Path(i.filename).name
                        if i.is_dir() or not short.lower().endswith(PICTURES) or i.file_size > 80_000_000:
                            continue
                        (folder / short).write_bytes(z.read(i))
            print(f"{name}/{f['name']}: {len(data) / 1e6:.1f} MB")
    if new:
        LIST.write_text(json.dumps(assets, indent=1, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
