#!/bin/sh
# The baseline's Piko.dylib: only the speed probe (PikoProbe.m), under Piko's install name, so X +
# NeoFreeBird run exactly as without Piko but are timed by the same code as the Piko build.
set -e
THEOS="${THEOS:-$HOME/theos}"
SDK="$(ls -d "$THEOS"/sdks/iPhoneOS16.5.sdk | head -1)"
cd "$(dirname "$0")"
"$THEOS/toolchain/linux/iphone/bin/clang" -target arm64-apple-ios15.0 -isysroot "$SDK" -fobjc-arc -O2 -dynamiclib \
  -framework UIKit -framework Foundation -framework QuartzCore -install_name @rpath/Piko.dylib \
  ../Piko/PikoProbe.m -o "${1:-baseline-Piko.dylib}"
