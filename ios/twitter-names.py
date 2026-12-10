#!/usr/bin/env python3
"""Twitter instead of X in what iOS itself shows for the app, in place in an .ipa.

NeoFreeBird's rebrand.sh renames the home-screen name and icons, but iOS also shows the
bundle's permission texts ("Capture and post videos with sound from X.") and CFBundleName.
Every Info.plist and <lang>.lproj/InfoPlist.strings of the app and its extensions gets
"X" as a word replaced by "Twitter" in *UsageDescription values and in names that are just "X".

  twitter-names.py <app.ipa>
"""
import io
import os
import plistlib
import re
import shutil
import sys
import tempfile
import zipfile

APP = "Payload/Twitter.app/"
WORD = re.compile(r"(?<![A-Za-z0-9_.\-])X(?![A-Za-z0-9_\-])")
ENTRY = re.compile(r'^(\s*"((?:[^"\\]|\\.)*)"\s*=\s*")((?:[^"\\]|\\.)*)("\s*;)', re.M)
NAMES = {"CFBundleName", "CFBundleDisplayName"}


def wanted(key):
    return key.endswith("UsageDescription")


def fix_value(key, value):
    if key in NAMES:
        return "Twitter" if value == "X" else value
    return WORD.sub("Twitter", value) if wanted(key) else value


def fix_plist(data):
    fmt = plistlib.FMT_BINARY if data.startswith(b"bplist") else plistlib.FMT_XML
    d = plistlib.loads(data)
    changed = 0
    for k, v in list(d.items()):
        if isinstance(v, str):
            nv = fix_value(k, v)
            if nv != v:
                d[k] = nv
                changed += 1
    return (plistlib.dumps(d, fmt=fmt), changed) if changed else (data, 0)


def fix_strings(data):
    if data.startswith(b"bplist"):
        return fix_plist(data)
    if data[:2] in (b"\xff\xfe", b"\xfe\xff"):
        text, enc = data.decode("utf-16"), "utf-16"
    else:
        text, enc = data.decode("utf-8"), "utf-8"
    changed = 0

    def sub(m):
        nonlocal changed
        nv = fix_value(m.group(2), m.group(3))
        if nv != m.group(3):
            changed += 1
        return m.group(1) + nv + m.group(4)

    out = ENTRY.sub(sub, text)
    return (out.encode(enc), changed) if changed else (data, 0)


def main(ipa):
    patched = {}
    with zipfile.ZipFile(ipa) as z:
        for n in z.namelist():
            if not n.startswith(APP):
                continue
            # the app's and its extensions' own Info.plist, not those of embedded frameworks
            depth_ok = "/Frameworks/" not in n[len(APP):]
            if n.endswith("/Info.plist") and depth_ok:
                data, c = fix_plist(z.read(n))
            elif n.endswith(".lproj/InfoPlist.strings") and depth_ok:
                data, c = fix_strings(z.read(n))
            else:
                continue
            if c:
                patched[n] = data
    for n in sorted(patched):
        print(f"  {n[len(APP):]}")
    if not patched:
        return
    tmp = tempfile.NamedTemporaryFile(dir=os.path.dirname(os.path.abspath(ipa)), suffix=".ipa", delete=False).name
    with zipfile.ZipFile(ipa) as src, zipfile.ZipFile(tmp, "w") as dst:
        for info in src.infolist():
            data = patched.get(info.filename)
            dst.writestr(info, data if data is not None else src.read(info), compress_type=info.compress_type)
    mode = os.stat(ipa).st_mode
    shutil.move(tmp, ipa)
    os.chmod(ipa, mode)
    print(f"twitter-names: {len(patched)} files")


if __name__ == "__main__":
    main(sys.argv[1])
