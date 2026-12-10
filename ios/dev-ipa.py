#!/usr/bin/env python3
"""Make a local dev IPA from a built Piko IPA (never publish it: it carries a session).

  dev-ipa.py <built.ipa> <Piko.dylib built with PIKO_DEV=1> <x.com cookies.txt> <handle> <out.ipa>

- swaps in the dev Piko.dylib (debug capture always on, written to Documents) and refreshes
  Piko.bundle from the source tree (strings, the Silero VAD weights from the Android resources);
- adds Piko.bundle/devlogin.json: the x.com session from a Netscape cookies export, which
  the dev build hands to NeoFreeBird's login (PikoDevLogin.m) on emulators whose web views
  cannot load x.com/login;
- sets UIFileSharingEnabled, so a computer can pull Documents/piko-capture over USB
  (afcclient --documents com.atebits.Tweetie2).
"""
import json
import os
import plistlib
import sys
import urllib.parse
import zipfile

APP = "Payload/Twitter.app/"
REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUNDLE_SRC = os.path.join(REPO, "ios/Piko/layout/Library/Application Support/Piko.bundle")
SILERO = os.path.join(REPO, "patches/src/main/resources/twitter/voice/silero_vad_v6.bin")


def bundle_files():
    """Piko.bundle as the build makes it: the generated strings plus the VAD weights."""
    out = {}
    for root, _, files in os.walk(BUNDLE_SRC):
        for f in files:
            if f.startswith("."):
                continue
            full = os.path.join(root, f)
            out[APP + "Piko.bundle/" + os.path.relpath(full, BUNDLE_SRC)] = full
    out[APP + "Piko.bundle/silero_vad_v6.bin"] = SILERO
    return out


def session(cookies_path, handle):
    cookies = []
    for line in open(cookies_path, encoding="utf-8"):
        if line.startswith("#HttpOnly_"):
            line = line[len("#HttpOnly_"):]
        if not line.strip() or line.startswith("#"):
            continue
        f = line.rstrip("\n").split("\t")
        if len(f) >= 7 and f[0].lstrip(".").endswith("x.com"):
            cookies.append({"domain": f[0], "name": f[5], "value": f[6]})
    by = {c["name"]: c["value"] for c in cookies}
    for k in ("auth_token", "ct0", "twid"):
        if not by.get(k):
            sys.exit(f"{cookies_path}: no {k} cookie for x.com")
    twid = urllib.parse.unquote(by["twid"]).strip('"')
    uid = twid.split("=", 1)[1] if "=" in twid else twid
    if not uid.isdigit():
        sys.exit("twid cookie: no user id")
    s = {"user_id": uid, "username": handle.lstrip("@"), "auth_token": by["auth_token"],
         "ct0": by["ct0"], "twid": by["twid"], "cookies": cookies}
    if by.get("auth_multi"):
        s["auth_multi"] = by["auth_multi"]
    return s


def main(ipa, dylib, cookies_path, handle, out):
    s = json.dumps(session(cookies_path, handle)).encode()
    fresh = bundle_files()
    with zipfile.ZipFile(ipa) as src, zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as dst:
        for info in src.infolist():
            if info.filename in fresh:
                continue
            data = src.read(info)
            if info.filename == APP + "Frameworks/Piko.dylib":
                data = open(dylib, "rb").read()
            elif info.filename == APP + "Info.plist":
                plist = plistlib.loads(data)
                plist["UIFileSharingEnabled"] = True
                data = plistlib.dumps(plist, fmt=plistlib.FMT_BINARY)
            dst.writestr(info, data, compress_type=info.compress_type)
        for name, path in fresh.items():
            info = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
            info.external_attr = 0o100644 << 16
            dst.writestr(info, open(path, "rb").read(), compress_type=zipfile.ZIP_DEFLATED)
        dst.writestr(APP + "Piko.bundle/devlogin.json", s)
    print(f"{out}: dev build (capture on, session for @{handle.lstrip('@')})")


if __name__ == "__main__":
    if len(sys.argv) != 6:
        sys.exit(__doc__)
    main(*sys.argv[1:])
