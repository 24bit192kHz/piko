#!/bin/sh
# verify.sh — static checks on the built APK (identity, library, hooks).
set -e
O=${1:-X-12.19.1-piko-rust-arm64-v8a.apk}
BT=$HOME/Downloads/android/tools/android-build-tools-36.0.0/android-16
echo "== library in the APK:"
unzip -v "$O" | grep -E "libpiko_core|lib/arm64-v8a/lib" | head -8
echo "== sha256 matches the cargo output:"
sha256sum core/out/arm64-v8a/libpiko_core.so | cut -c1-16
unzip -p "$O" lib/arm64-v8a/libpiko_core.so | sha256sum | cut -c1-16
echo "== applied patches:"
grep -c "Applied:" "$O.log" 2>/dev/null || grep -c "Applied:" X-12.19.1-piko-rust-arm64-v8a.log
grep -iE "Rust decision core|Hide sponsored|Country filter" X-12.19.1-piko-rust-arm64-v8a.log | head -5
echo "== extractNativeLibs:"
$BT/aapt2 dump xmltree "$O" --file AndroidManifest.xml 2>/dev/null | grep -i "extractNativeLibs" || echo "(default)"
echo "== dex storage (all stored?):"
unzip -v "$O" | awk '$8 ~ /^classes/ && $2 != "Stored" {print "NOT STORED:", $8}' | head -4
echo "ok"
