#!/usr/bin/env bash
# build-ios.sh — Piko for iOS, from the same sources as the Android app.
#
#   ios/build-ios.sh <decrypted X .ipa>      X + NeoFreeBird (official release) + Piko
#   ios/build-ios.sh --nfb-ipa               NeoFreeBird's own sideloaded IPA + Piko
#   ios/build-ios.sh --selftest <…>          test build: replays the Android core's answers
#                                            (core/examples/selftest_expected.rs) on the device
#                                            at launch and shows PASS/FAIL + timings. Never publish it.
#
# Steps: the shared settings/strings (scripts/gen-platforms.py) → the shared Rust
# core as an iOS static library → the Piko tweak (Theos, rootless .deb) → the
# sideload .ipa (cyan) → the SideStore/AltStore source (ios/altsource.json).
#
# NeoFreeBird is never modified or rebuilt: its official release (deb + the
# sideload-only pieces from its sideloaded IPA) is downloaded once per version.
# Updating it = changing NFB_VERSION / NFB_X below.
#
# Env: THEOS (default ~/theos), cyan on PATH, the aarch64-apple-ios Rust target.
set -euo pipefail

NFB_VERSION="${NFB_VERSION:-7.4.0}"
NFB_X="${NFB_X:-12.46.1}"   # the X version NeoFreeBird's own sideloaded IPA carries

P="$(cd "$(dirname "$0")/.." && pwd)"
IOS="$P/ios"
# gen-platforms.py writes the iOS outputs here (in piko-ios, scripts/ is a link into the piko-android submodule).
export PIKO_IOS_ROOT="$P"
OUT="$IOS/out"
CACHE="$IOS/.cache/nfb-$NFB_VERSION"
export THEOS="${THEOS:-$HOME/theos}"

base=""
mode="x"
selftest=0
if [ "${1:-}" = "--selftest" ]; then selftest=1; shift; fi
case "${1:-}" in
  --nfb-ipa) mode="nfb" ;;
  "") echo "usage: $0 <decrypted X .ipa> | --nfb-ipa" >&2; exit 2 ;;
  *) base="$(realpath "$1")" ;;
esac

mkdir -p "$OUT" "$CACHE"

echo "== gen-platforms"
python3 "$P/scripts/gen-platforms.py"

echo "== cargo: the core for aarch64-apple-ios (Piko.dylib), and with DeepFilterNet3 for voice notes (PikoDenoise.dylib)"
# soniqo's DeepFilterNet3 graph (checked by SHA-256), compiled into the core as in Android's libpikodf.
"$P/native/pikodf/fetch.sh" --model-only
# tract's ARM kernels are assembled by cc-rs: Theos's clang and SDK stand in for xcrun.
SDK="$(ls -d "$THEOS"/sdks/iPhoneOS*.sdk | head -1)"
(cd "$P/core" && export SDKROOT="$SDK" CC_aarch64_apple_ios="$THEOS/toolchain/linux/iphone/bin/clang" \
  AR_aarch64_apple_ios="$THEOS/toolchain/linux/iphone/bin/ar" IPHONEOS_DEPLOYMENT_TARGET=15.0 \
  && cargo rustc --release --lib --crate-type staticlib --target aarch64-apple-ios -j 24 \
  && CARGO_TARGET_DIR=target-denoise cargo rustc --release --lib --crate-type staticlib --target aarch64-apple-ios -j 24 --features denoise)

BUNDLE="$IOS/Piko/layout/Library/Application Support/Piko.bundle"
# Voice notes: the Silero VAD weights the Android app ships (one copy, in the Android resources).
cp "$P/patches/src/main/resources/twitter/voice/silero_vad_v6.bin" "$BUNDLE/"
rm -rf "$BUNDLE/selftest"
if [ "$selftest" = 1 ]; then
  echo "== selftest: the Android core's answers for the captured responses"
  mkdir -p "$BUNDLE/selftest"
  trap 'rm -rf "$BUNDLE/selftest"' EXIT
  (cd "$P/core" && cargo run -q --release --example selftest_expected -- "$BUNDLE/selftest/selftest.json")
  cp "$P"/core/tests/*.json "$BUNDLE/selftest/"
fi

echo "== theos: PikoDenoise.dylib"
(cd "$IOS/PikoDenoise" && rm -rf .theos && make FINALPACKAGE=1 -j8 >/dev/null)
DENOISE_DYLIB="$IOS/PikoDenoise/.theos/obj/PikoDenoise.dylib"
[ -s "$DENOISE_DYLIB" ] || { echo "PikoDenoise.dylib missing"; exit 1; }

echo "== theos: Piko.deb"
(cd "$IOS/Piko" && rm -rf .theos packages && make package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=rootless PIKO_SELFTEST="$selftest" PIKO_DEV= PIKO_PROBE= -j8 >/dev/null)
# A release never carries the dev login or probes (an ambient PIKO_DEV must not leak in).
if strings -n 6 "$IOS/Piko/.theos/obj/Piko.dylib" | grep -q -E "dev login|devlogin|piko-probe"; then
  echo "Piko.dylib has dev code in it: refusing to package" >&2; exit 1
fi
PIKO_DEB="$(ls "$IOS"/Piko/packages/*.deb | head -1)"
PIKO_VERSION="$(sed -n 's/^Version: //p' "$IOS/Piko/control")"
echo "   $PIKO_DEB"

pin() { # name: its pinned value for this NeoFreeBird version (ios/nfb-pins.txt)
  awk -v v="$NFB_VERSION" -v n="$1" '$1 == v && $2 == n { print $3 }' "$IOS/nfb-pins.txt"
}
fetch() { # url file: downloaded once per NeoFreeBird version, checked against its pinned SHA-256
  local want; want="$(pin "$2")"
  [ -n "$want" ] || { echo "no pinned SHA-256 for $2 (NeoFreeBird $NFB_VERSION) in ios/nfb-pins.txt" >&2; exit 1; }
  if [ ! -s "$CACHE/$2" ]; then
    curl -fsSL -o "$CACHE/$2.part" "$1"
    mv "$CACHE/$2.part" "$CACHE/$2"
  fi
  echo "$want  $CACHE/$2" | sha256sum -c --quiet - || { echo "$2: SHA-256 differs from the pinned one" >&2; rm -f "$CACHE/$2"; exit 1; }
}
REL="https://github.com/NeoFreeBird/app/releases/download/v$NFB_VERSION"
NFB_IPA="NeoFreeBird-sideloaded-X_${NFB_VERSION}_${NFB_X}.ipa"
echo "== NeoFreeBird $NFB_VERSION (official release)"
fetch "$REL/$NFB_IPA" "$NFB_IPA"

case "$mode" in
  nfb)
    ipa="$OUT/Piko-NeoFreeBird-${NFB_VERSION}-X-${NFB_X}.ipa"
    echo "== cyan: NeoFreeBird's IPA + Piko"
    PATH="/usr/bin:$PATH" cyan -i "$CACHE/$NFB_IPA" -o "$ipa" --overwrite -f "$PIKO_DEB"
    x_version="$NFB_X"
    ;;
  x)
    fetch "$REL/com.nfb.tweak_${NFB_VERSION}-1%2Bdebug_iphoneos-arm64.deb" "nfb.deb"
    # The sideload-only pieces of NeoFreeBird's own IPA (its build.sh --sideloaded).
    if [ ! -f "$CACHE/side/zxPluginsInject.dylib" ]; then
      rm -rf "$CACHE/side" && mkdir -p "$CACHE/side"
      unzip -q -o "$CACHE/$NFB_IPA" 'Payload/Twitter.app/Frameworks/zxPluginsInject.dylib' \
        'Payload/Twitter.app/PlugIns/OpenTwitterSafariExtension.appex/*' -d "$CACHE/side/x"
      mv "$CACHE/side/x/Payload/Twitter.app/Frameworks/zxPluginsInject.dylib" "$CACHE/side/"
      mv "$CACHE/side/x/Payload/Twitter.app/PlugIns/OpenTwitterSafariExtension.appex" "$CACHE/side/"
      rm -rf "$CACHE/side/x"
    fi
    x_version="$(unzip -p "$base" 'Payload/*.app/Info.plist' | python3 -I -c 'import plistlib,sys;print(plistlib.loads(sys.stdin.buffer.read())["CFBundleShortVersionString"])')"
    ipa="$OUT/Piko-NeoFreeBird-${NFB_VERSION}-X-${x_version}.ipa"
    echo "== cyan: X $x_version + NeoFreeBird + Piko"
    PATH="/usr/bin:$PATH" cyan -i "$base" -o "$ipa" --overwrite --ignore-encrypted -uw \
      -f "$CACHE/side/zxPluginsInject.dylib" "$CACHE/nfb.deb" "$PIKO_DEB"
    # As NeoFreeBird's inject_appex: its Safari extension in, the crash reporter out (SideStore).
    tmp="$(mktemp -d)"
    unzip -q "$ipa" -d "$tmp"
    rm -rf "$tmp/Payload/Twitter.app/Extensions/CrashReporterExtension Production.appex"
    mkdir -p "$tmp/Payload/Twitter.app/PlugIns"
    cp -R "$CACHE/side/OpenTwitterSafariExtension.appex" "$tmp/Payload/Twitter.app/PlugIns/"
    rm -f "$ipa"
    (cd "$tmp" && zip -qry "$ipa" Payload)
    rm -rf "$tmp"
    ;;
esac

# The old Twitter look (name, blue bird icons; NeoFreeBird then defaults to Twitter's names,
# blue launch screen and blue top-bar bird): NeoFreeBird's own rebrand.sh at the same
# release, with the icon pack its release workflow uses for its "Twitter" IPAs.
echo "== Twitter branding (NeoFreeBird rebrand.sh)"
NFB_SRC="$CACHE/src"
[ -d "$NFB_SRC/.git" ] || git clone -q --depth 1 --branch "v$NFB_VERSION" https://github.com/NeoFreeBird/app "$NFB_SRC"
# Its rebrand.sh runs here: only the pinned commit of the tag.
[ "$(git -C "$NFB_SRC" rev-parse HEAD)" = "$(pin git-tag)" ] || { echo "NeoFreeBird v$NFB_VERSION is not the pinned commit" >&2; exit 1; }
PACK_URL="$(sed -n 's/.*default: "\(https:[^"]*\.zip\)".*/\1/p' "$NFB_SRC/.github/workflows/release.yml" | head -1)"
fetch "$PACK_URL" icons.zip
twitter_ipa="${ipa/Piko-NeoFreeBird/Piko-Twitter}"
PATH="/usr/bin:$PATH" "$NFB_SRC/rebrand.sh" --twitter-branding --resource-pack "$CACHE/icons.zip" -o "$twitter_ipa" "$ipa"
rm -f "$ipa"
ipa="$twitter_ipa"
echo "== NeoFreeBird strings: English for untranslated keys"
python3 -I "$IOS/fill-nfb-strings.py" "$ipa"
echo "== Twitter in iOS's permission texts and bundle name"
python3 -I "$IOS/twitter-names.py" "$ipa"
echo "== FLEX loaded only in Debug mode (PikoLazyFlex.m), the denoiser only for voice notes (PikoVoice.x)"
tmp="$(mktemp -d)"
unzip -q "$ipa" -d "$tmp"
fw="$tmp/Payload/Twitter.app/Frameworks"
[ -f "$fw/libbhFLEX.dylib" ] && mv "$fw/libbhFLEX.dylib" "$fw/libbhFLEX-lazy.dylib"
cp "$DENOISE_DYLIB" "$fw/PikoDenoise.dylib"
rm -f "$ipa"
(cd "$tmp" && zip -qry "$ipa" Payload)
rm -rf "$tmp"
if [ "$selftest" = 1 ]; then
  mv "$ipa" "${ipa%.ipa}-selftest.ipa"
  echo "built $(du -h "${ipa%.ipa}-selftest.ipa" | cut -f1) ${ipa%.ipa}-selftest.ipa (test build, not for the source)"
  exit 0
fi

echo "== SideStore/AltStore source"
python3 -I "$IOS/altsource.py" --ipa "$ipa" --version "$PIKO_VERSION" --x-version "$x_version" \
  --nfb "$NFB_VERSION" --out "$IOS/altsource.json"
echo "built $(du -h "$ipa" | cut -f1) $ipa"
