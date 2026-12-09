#!/usr/bin/env bash
# run.sh <piko-capture dir> <replay REPLAY_OUT dir> [work dir]
# Runs the iPhone's captured responses through the Android app's own libpiko_core.so
# (patches/.../arm64-v8a, loaded with System.loadLibrary in an app process, as the patched
# X app does) on an Android emulator or device, and compares hidden entries, hidden-log
# reasons and name flags with what the iPhone did. Needs ANDROID_SDK_ROOT (build-tools,
# platforms/android-34), a JDK, and one adb device (ANDROID_SERIAL to pick it).
set -euo pipefail
cap=$1 out=$2 work=${3:-$(mktemp -d)}
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
sdk=${ANDROID_SDK_ROOT:?set ANDROID_SDK_ROOT}
bt=$(ls -d "$sdk"/build-tools/* | sort -V | tail -1)
aj=$sdk/platforms/android-34/android.jar
adb=$sdk/platform-tools/adb
pkg=app.piko.jnicheck
lib=$repo/patches/src/main/resources/twitter/native/lib/arm64-v8a/libpiko_core.so

python3 -I "$here/prepare.py" "$cap" "$out" "$work"

b=$work/build; rm -rf "$b"; mkdir -p "$b/cls" "$b/apk/lib/arm64-v8a"
javac --release 8 -classpath "$aj" -d "$b/cls" $(find "$here/src" -name '*.java')
"$bt/d8" --min-api 26 --lib "$aj" --output "$b/apk" $(find "$b/cls" -name '*.class')
cp "$lib" "$b/apk/lib/arm64-v8a/"
"$bt/aapt2" link -o "$b/base.apk" --manifest "$here/AndroidManifest.xml" -I "$aj"
(cd "$b/apk" && zip -q -r ../base.apk classes.dex && zip -q -0 -r ../base.apk lib)
"$bt/zipalign" -f -p 4 "$b/base.apk" "$b/aligned.apk"
[ -f "$work/check.keystore" ] || keytool -genkeypair -keystore "$work/check.keystore" -storepass android \
    -keypass android -alias k -keyalg RSA -keysize 2048 -validity 3650 -dname CN=jnicheck >/dev/null 2>&1
"$bt/apksigner" sign --ks "$work/check.keystore" --ks-pass pass:android --out "$b/check.apk" "$b/aligned.apk" 2>/dev/null

"$adb" uninstall $pkg >/dev/null 2>&1 || true
"$adb" install "$b/check.apk" >/dev/null
ext=/sdcard/Android/data/$pkg/files
"$adb" shell "rm -rf $ext; mkdir -p $ext"
for x in store bodies manifest.txt; do "$adb" push "$work/$x" "$ext/" >/dev/null; done
# Files pushed by adb belong to shell; the app reads them under its own uid.
if "$adb" root >/dev/null 2>&1; then
    "$adb" wait-for-device
    uid=$("$adb" shell stat -c %u /data/data/$pkg | tr -d '\r')
    "$adb" shell "chown -R $uid:$uid /data/media/0/Android/data/$pkg/files"
fi
"$adb" shell am instrument -w $pkg/.Runner | tr -d '\r' | grep -E 'abi=|err=|CODE' || true
"$adb" pull "$ext/result.txt" "$work/result.txt" >/dev/null
python3 -I "$here/compare.py" "$work" "$out"
