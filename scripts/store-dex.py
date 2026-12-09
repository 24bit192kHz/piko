#!/usr/bin/env python3
"""compress-dex.py in.apk out.apk — rewrite an APK with every classes*.dex stored (uncompressed) (others kept as they are)."""
import sys, zipfile
src, dst = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(src) as zin, zipfile.ZipFile(dst, "w") as zout:
    for info in zin.infolist():
        data = zin.read(info.filename)
        out = zipfile.ZipInfo(info.filename, date_time=info.date_time)
        out.external_attr = info.external_attr
        is_dex = info.filename.startswith("classes") and info.filename.endswith(".dex")
        out.compress_type = zipfile.ZIP_STORED if is_dex else info.compress_type
        zout.writestr(out, data, compresslevel=9 if out.compress_type == zipfile.ZIP_DEFLATED else None)
