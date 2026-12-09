#!/usr/bin/env python3
"""Fill NeoFreeBird's untranslated strings with English, in place in an .ipa.

NFB's BHTBundle asks NSBundle for a key with the key itself as the fallback, so a
language that lacks a key (German lacks 149 of 343) shows the raw key, e.g.
LOG_IN_TITLE on the login screen. Android falls back to English; this gives the
iOS app the same behaviour without touching NFB's source: every
BHTwitter.bundle/<lang>.lproj/Localizable.strings gets the English entries it is
missing appended.

  fill-nfb-strings.py <app.ipa>
"""
import os
import re
import shutil
import sys
import tempfile
import zipfile

PREFIX = "Payload/Twitter.app/BHTwitter.bundle/"
ENTRY = re.compile(r'^\s*"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;', re.M)


def entries(text):
    return {m.group(1): m.group(0).strip() for m in ENTRY.finditer(text)}


def main(ipa):
    with zipfile.ZipFile(ipa) as z:
        names = [n for n in z.namelist() if n.startswith(PREFIX) and n.endswith(".lproj/Localizable.strings")]
        en_name = PREFIX + "en.lproj/Localizable.strings"
        if en_name not in names:
            sys.exit(f"{ipa}: no {en_name}")
        en = entries(z.read(en_name).decode("utf-8"))
        patched = {}
        for n in names:
            if n == en_name:
                continue
            text = z.read(n).decode("utf-8")
            missing = [line for k, line in en.items() if k not in entries(text)]
            if missing:
                patched[n] = text.rstrip("\n") + "\n\n/* English fallback (fill-nfb-strings.py) */\n" + "\n".join(missing) + "\n"
                print(f"  {n[len(PREFIX):]}: +{len(missing)} English")
    if not patched:
        return
    tmp = tempfile.NamedTemporaryFile(dir=ipa.rsplit("/", 1)[0] if "/" in ipa else ".", suffix=".ipa", delete=False).name
    with zipfile.ZipFile(ipa) as src, zipfile.ZipFile(tmp, "w") as dst:
        for info in src.infolist():
            data = patched[info.filename].encode("utf-8") if info.filename in patched else src.read(info)
            dst.writestr(info, data, compress_type=info.compress_type)
    mode = os.stat(ipa).st_mode
    shutil.move(tmp, ipa)
    os.chmod(ipa, mode)


if __name__ == "__main__":
    main(sys.argv[1])
