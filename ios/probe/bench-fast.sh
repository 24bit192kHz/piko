#!/bin/bash
# bench-fast.sh VARIANT N : as bench.sh (same install), then N cold launches from the home screen icon up to the
# first frame only (15 s each, no scrolling): for launch-time comparisons with more runs.
V=$1; N=${2:-4}; J=${J:?set J to the work dir}; R=/tmp/apple-codesign-0.29.0-x86_64-unknown-linux-musl/rcodesign
H=~/test/inferno/helper/h
rm -rf $J/signB; cp -a $J/sign3 $J/signB
D=$V; [ "$V" = noflex ] && D=piko-probe
cp $J/$D-Piko.dylib $J/signB/Payload/Twitter.app/Frameworks/Piko.dylib
# noflex: Piko without NeoFreeBird's FLEX inspector loaded at launch
[ "$V" = noflex ] && rm -f $J/signB/Payload/Twitter.app/Frameworks/libbhFLEX.dylib
# stock: official X with only the probe (NeoFreeBird and its helpers are weak-linked, so removing them is enough)
[ "$V" = stock ] && rm -f $J/signB/Payload/Twitter.app/Frameworks/{BHTwitter,CallessKit,libbhFLEX}.dylib
cd $J/signB; $R sign --pem-file /tmp/piko-cert.pem --team-name "${TEAM_ID:?set TEAM_ID to the signing team}" --entitlements-xml-file /tmp/ent-rel.xml Payload/Twitter.app >/dev/null 2>&1
rm -f ~/test/inferno/data/Twitter-m*.ipa ~/test/inferno/data/Twitter-bench.ipa; zip -q -r -y ~/test/inferno/data/Twitter-bench.ipa Payload
quit_app() { cd ~/test/inferno; $J/key.sh f6 >/dev/null 2>&1; sleep 2; ./run.sh drag 414 1780 414 1100 40 >/dev/null; sleep 3; ./run.sh drag 414 900 414 150 15 >/dev/null; sleep 2; $J/key.sh f6 >/dev/null 2>&1; sleep 2; }
quit_app
timeout 420 $H "timeout 400 ideviceinstaller install /mnt/data/Twitter-bench.ipa" 2>&1 | tail -1
$H 'pkill -x ideviceinstalle; true'; sleep 10
$H 'printf "rm /Documents/piko-probe.log\nexit\n" | afcclient --documents com.atebits.Tweetie2 >/dev/null 2>&1'
# The icon lives in the App Library after a reinstall: found once by colour (findbird.py), then tapped there.
library() { cd ~/test/inferno; $J/key.sh f6 >/dev/null 2>&1; sleep 3; for k in 1 2 3; do ./run.sh drag 700 1000 100 1000 10 >/dev/null; sleep 1.5; done; sleep 2; }
library; ./run.sh shot $J/lib.png >/dev/null; XY=$(python3 $J/findbird.py $J/lib.png) || { echo "icon not found"; exit 1; }
echo "icon at $XY"
for i in $(seq 1 $N); do
  quit_app
  library
  ./run.sh tap $XY >/dev/null
  # A small icon in an App Library group opens the group: then the big icon there (only when X is not
  # what shows, whose blue compose button has the icon's colour). Marks count from process start.
  sleep 3; ./run.sh shot $J/lib2.png >/dev/null
  if python3 -c "
from PIL import Image; import sys; im=Image.open('$J/lib2.png').convert('RGB'); p=im.getpixel((414,140)); q=im.getpixel((20,300))
sys.exit(0 if p != (29,155,240) and min(q) < 235 else 1)"; then
    XY2=$(python3 $J/findbird.py $J/lib2.png) && ./run.sh tap $XY2 >/dev/null
  fi
  sleep 15
done
quit_app
$H 'rm -f /tmp/pp.log; printf "get /Documents/piko-probe.log /tmp/pp.log\nexit\n" | afcclient --documents com.atebits.Tweetie2 >/dev/null 2>&1; cat /tmp/pp.log' | tee $J/probe-$V.log
