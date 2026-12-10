#!/usr/bin/env python3
"""Android setting defaults vs what the iOS app does by default, for every setting iOS hands to
NeoFreeBird (spec/ios-parity.txt "nfb:" rows): NeoFreeBird's own default for each key, from its
BHTSettings.m at the pinned release. Prints the rows where they differ."""
import re, sys, importlib.util
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("gp", ROOT / "scripts/gen-platforms.py")
gp = importlib.util.module_from_spec(spec); spec.loader.exec_module(gp)
settings = gp.parse_settings()
nfb_src = next((ROOT / "ios/.cache").glob("nfb-*/src/src/Core/BHTSettings.m")).read_text()
nfb = {}
for m in re.finditer(r'@"key"\s*:\s*@"(\w+)"(.*?)(?=@\{\s*@"key"|\Z)', nfb_src, re.S):
    d = re.search(r'@"default"\s*:\s*@\(?(\w+|"[^"]*")\)?', m.group(2))
    nfb[m.group(1)] = d.group(1) if d else "NO"
rows = []
for line in (ROOT / "spec/ios-parity.txt").read_text().splitlines():
    if line.startswith("#") or not line.strip(): continue
    name, verdict = line.split(None, 1)
    if not verdict.startswith("nfb:"): continue
    keys = verdict[4:].split()[0].split(",")
    typ, key, default = settings.get(name, ("?", "?", None))
    rows.append((name, default, {k: nfb.get(k, "?") for k in keys}, verdict))
for name, d, ks, v in rows:
    print(f"{name:40} android={d!s:6} nfb={ks}")
