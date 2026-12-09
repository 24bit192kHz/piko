#!/usr/bin/env python3
"""store-natives.py in.apk out.apk — rewrite an APK with every classes*.dex and
lib/*.so entry stored (uncompressed), the way `extractNativeLibs=false` needs;
other entries keep how they are compressed."""
import sys, zipfile
src, dst = sys.argv[1], sys.argv[2]
def stored(name: str) -> bool:
    return (name.startswith("classes") and name.endswith(".dex")) or (
        name.startswith("lib/") and name.endswith(".so")
    )
with zipfile.ZipFile(src) as zin, zipfile.ZipFile(dst, "w") as zout:
    for info in zin.infolist():
        data = zin.read(info.filename)
        out = zipfile.ZipInfo(info.filename, date_time=info.date_time)
        out.external_attr = info.external_attr
        out.compress_type = zipfile.ZIP_STORED if stored(info.filename) else info.compress_type
        zout.writestr(out, data, compresslevel=9 if out.compress_type == zipfile.ZIP_DEFLATED else None)
