#!/usr/bin/env python3
"""Make a local dev IPA from a built Piko IPA (never publish it: it carries a session).

  dev-ipa.py <built.ipa> <Piko.dylib built with PIKO_DEV=1> <x.com cookies.txt> <handle> <out.ipa>

- swaps in the dev Piko.dylib (debug capture always on, written to Documents);
- adds Piko.bundle/devlogin.json: the x.com session from a Netscape cookies export, which
  the dev build hands to NeoFreeBird's login (PikoDevLogin.m) on emulators whose web views
  cannot load x.com/login;
- sets UIFileSharingEnabled, so a computer can pull Documents/piko-capture over USB
  (afcclient --documents com.atebits.Tweetie2).
"""
import json
import plistlib
import sys
import urllib.parse
import zipfile

APP = "Payload/Twitter.app/"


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
    with zipfile.ZipFile(ipa) as src, zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as dst:
        for info in src.infolist():
            data = src.read(info)
            if info.filename == APP + "Frameworks/Piko.dylib":
                data = open(dylib, "rb").read()
            elif info.filename == APP + "Info.plist":
                plist = plistlib.loads(data)
                plist["UIFileSharingEnabled"] = True
                data = plistlib.dumps(plist, fmt=plistlib.FMT_BINARY)
            dst.writestr(info, data, compress_type=info.compress_type)
        dst.writestr(APP + "Piko.bundle/devlogin.json", s)
    print(f"{out}: dev build (capture on, session for @{handle.lstrip('@')})")


if __name__ == "__main__":
    if len(sys.argv) != 6:
        sys.exit(__doc__)
    main(*sys.argv[1:])
