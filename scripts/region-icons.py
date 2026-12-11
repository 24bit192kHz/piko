#!/usr/bin/env python3
"""The Android app's region icons (vector drawables piko_region_*) as PNGs for the iOS app
(Piko.bundle/regions/<kind>@2x.png, @3x.png), so both draw the same tag for a region."""
import re, subprocess, tempfile
import os
from pathlib import Path
ROOT = Path(__file__).resolve().parent.parent
# In piko-ios this script is reached through the piko-android submodule; PIKO_IOS_ROOT names the iOS tree.
IOS_ROOT = Path(os.environ.get("PIKO_IOS_ROOT") or ROOT)
SRC = ROOT / "patches/src/main/resources/twitter/country/drawable"
OUT = IOS_ROOT / "ios/Piko/layout/Library/Application Support/Piko.bundle/regions"
OUT.mkdir(parents=True, exist_ok=True)
A = "{http://schemas.android.com/apk/res/android}"
import xml.etree.ElementTree as ET
for f in sorted(SRC.glob("piko_region_*.xml")):
    v = ET.parse(f).getroot()
    w, h = v.get(A + "viewportWidth"), v.get(A + "viewportHeight")
    paths = "".join(f'<path fill="{p.get(A + "fillColor")}" d="{p.get(A + "pathData")}"/>' for p in v.iter("path"))
    svg = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" width="{w}" height="{h}">{paths}</svg>'
    kind = f.stem[len("piko_region_"):]
    with tempfile.NamedTemporaryFile("w", suffix=".svg") as t:
        t.write(svg); t.flush()
        for s in (2, 3):
            subprocess.run(["rsvg-convert", "-z", str(s), "-o", str(OUT / f"{kind}@{s}x.png"), t.name], check=True)
    print(kind)
