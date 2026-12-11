#!/usr/bin/env python3
"""Writes the SideStore/AltStore source for Piko for iOS (ios/altsource.json).

Add the source's raw URL in SideStore once; every release built by
build-ios.sh and published as a GitHub release then arrives as an update.
A new version is prepended; earlier versions stay listed.
"""

import argparse
import datetime
import json
import os
from pathlib import Path

REPO = os.environ.get("PIKO_REPO", "24bit192kHz/piko-ios")
# The source and its icon are served by the download page (24bit192kHz/piko-plus, GitHub Pages).
SITE = os.environ.get("PIKO_SITE", "https://24bit192khz.github.io/piko-plus")
SOURCE_URL = f"{SITE}/altsource.json"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ipa", required=True)
    ap.add_argument("--version", required=True)
    ap.add_argument("--x-version", required=True)
    ap.add_argument("--nfb", required=True)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()

    ipa = Path(a.ipa)
    tag = f"ios-v{a.version}"
    version = {
        "version": a.version,
        "buildVersion": f"{a.version}+x{a.x_version}",
        "date": datetime.date.today().isoformat(),
        "localizedDescription": f"X {a.x_version}, NeoFreeBird {a.nfb}, Piko {a.version}.",
        "downloadURL": f"https://github.com/{REPO}/releases/download/{tag}/{ipa.name}",
        "size": ipa.stat().st_size,
        "minOSVersion": "15.0",
    }

    out = Path(a.out)
    try:
        source = json.loads(out.read_text())
    except (OSError, ValueError):
        source = None
    if not source:
        source = {
            "name": "Piko",
            "identifier": "app.piko.ios.source",
            "sourceURL": SOURCE_URL,
            "website": SITE,
            "apps": [{
                "name": "Piko",
                "bundleIdentifier": "com.atebits.Tweetie2",
                "developerName": "piko",
                "subtitle": "X with Piko's filters and NeoFreeBird",
                "localizedDescription": "The rules of Piko for Android (ads, countries, muted words, "
                                        "unfollowed threads, withheld accounts) on iOS, next to NeoFreeBird.",
                "iconURL": f"{SITE}/icon.png",
                "versions": [],
                "appPermissions": {"entitlements": [], "privacy": {}},
            }],
            "news": [],
        }
    app = source["apps"][0]
    app["versions"] = [version] + [v for v in app["versions"] if v.get("buildVersion") != version["buildVersion"]]
    out.write_text(json.dumps(source, indent=2, ensure_ascii=False) + "\n")
    print(f"   {out} ({len(app['versions'])} versions)")


if __name__ == "__main__":
    main()
