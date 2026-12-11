#!/bin/bash
# bench-ab.sh BLOCKS [LAUNCHES] [build] : launch-time A/B on the emulated iPhone, Piko against official X, in
# alternating blocks so both see the same drift in host load. Both are installed in turn as com.atebits.Tweetie2, so
# they share one data container. Stock X can't use NeoFreeBird's cookie-login account, so it runs signed out (and
# signs the app out): compare dylib (pre-main), launched (didFinishLaunching) and first_frame, not posts. Use an even
# BLOCKS so the last block is Piko's and the emulator ends signed in.
#   piko : $J/sign3 with $PIKO_DYLIB (default $J/dev-Piko.dylib: make PIKO_DEV=1 PIKO_PROBE=1; on the emulator only
#          the dev build keeps the account signed in, and its first launch after an install signs in again)
#   stock: X's own frameworks only (no NeoFreeBird, no Piko) and $J/stockss-Piko.dylib: the probe plus Piko's
#          sideload fix, which a re-signed X needs to read its sign-in (cheaper than zxPluginsInject)
# Each block: install, one launch not counted (one-time work after an install), LAUNCHES cold launches from
# Spotlight. Results: $J/ab-piko.log and $J/ab-stock.log (the probe's lines, ms from process start).
B=${1:-4}; M=${2:-3}; J=${J:?set J to the work dir}; R=/tmp/apple-codesign-0.29.0-x86_64-unknown-linux-musl/rcodesign
H=~/test/inferno/helper/h; TEAM=${TEAM_ID:?set TEAM_ID to the signing team}
key() { $J/key.sh "$1" >/dev/null 2>&1; sleep 0.15; }
# A tap over one QMP connection: run.sh's tap opens one per event, and socat's ~0.5 s linger between button down
# and up makes iOS see a long press (accent popups, quick actions, home-screen edit mode).
ftap() {
  local ev='{"execute":"input-send-event","arguments":{"events":'
  { printf '%s\n' '{"execute":"qmp_capabilities"}' \
      "$ev[{\"type\":\"abs\",\"data\":{\"axis\":\"x\",\"value\":$(($1 * 32767 / 828))}},{\"type\":\"abs\",\"data\":{\"axis\":\"y\",\"value\":$(($2 * 32767 / 1792))}},{\"type\":\"btn\",\"data\":{\"down\":true,\"button\":\"left\"}}]}}"
    sleep 0.07
    printf '%s\n' "$ev[{\"type\":\"btn\",\"data\":{\"down\":false,\"button\":\"left\"}}]}}"; } |
    socat -t 0.2 - UNIX-CONNECT:$HOME/test/inferno/data/qmp.sock >/dev/null
}
# QEMU's keyboard doesn't reach iOS text fields: the on-screen (German) keyboard is tapped instead.
declare -A KX=([q]=40 [w]=117 [e]=191 [r]=266 [t]=340 [z]=414 [u]=489 [i]=563 [o]=638 [p]=712
  [a]=41 [s]=117 [d]=191 [f]=266 [g]=341 [h]=415 [j]=489 [k]=563 [l]=638 [y]=191 [x]=266 [c]=341 [v]=415 [b]=489 [n]=563 [m]=638)
declare -A KY=([q]=1250 [w]=1250 [e]=1250 [r]=1250 [t]=1250 [z]=1250 [u]=1250 [i]=1250 [o]=1250 [p]=1250
  [a]=1360 [s]=1360 [d]=1360 [f]=1360 [g]=1360 [h]=1360 [j]=1360 [k]=1360 [l]=1360 [y]=1473 [x]=1473 [c]=1473 [v]=1473 [b]=1473 [n]=1473 [m]=1473)
type_word() { local w=$1 i c; for ((i = 0; i < ${#w}; i++)); do c=${w:i:1}; ftap ${KX[$c]} ${KY[$c]}; sleep 0.3; done; }
quit_app() { cd ~/test/inferno; key f6; sleep 2; ./run.sh drag 414 1780 414 1100 40 >/dev/null; sleep 3; ./run.sh drag 414 900 414 150 15 >/dev/null; sleep 2; key f6; sleep 2; }
# Text in a box of the current screen (828x1792), read by tesseract.
ocr() { (cd ~/test/inferno && ./run.sh shot $J/ab-shot.png >/dev/null) && python3 -I -c '
import sys; from PIL import Image
Image.open(sys.argv[1]).crop(tuple(map(int, sys.argv[3:7]))).save(sys.argv[2])' $J/ab-shot.png $J/ab-crop.png "$@" && tesseract $J/ab-crop.png - 2>/dev/null; }
# Waits up to ~30 s for the box to read $1 (case ignored).
wait_text() { local want=$1 i; shift; for i in $(seq 15); do ocr "$@" | grep -qi "$want" && return 0; sleep 1; done; return 1; }
launch() { # Spotlight from the home screen's search button; types the name on the on-screen keyboard, opens the top hit
  cd ~/test/inferno; key f6; sleep 2; ftap 414 1491
  wait_text leerzeichen 216 1545 612 1625 || { echo "launch $1: no Spotlight" >&2; key f6; return 1; }
  for k in 1 2 3 4 5 6 7 8 9 10; do ftap 774 1473; sleep 0.15; done   # backspace: clears text left from before (the field's x button is absent when it is empty, and a tap there closes Spotlight)
  type_word "$1"
  wait_text "$1" 20 350 300 410 || { echo "launch $1: top hit is not $1" >&2; key f6; return 1; }
  ftap 128 290   # the top hit's icon (a short tap: a long press opens its quick actions)
}
if [ "$3" = build ] || [ ! -f ~/test/inferno/data/Twitter-abP.ipa ]; then
  rm -rf $J/signP $J/signS; cp -a $J/sign3 $J/signP; cp -a $J/sign3 $J/signS
  cp ${PIKO_DYLIB:-$J/dev-Piko.dylib} $J/signP/Payload/Twitter.app/Frameworks/Piko.dylib
  S=$J/signS/Payload/Twitter.app
  cp $J/stockss-Piko.dylib $S/Frameworks/Piko.dylib
  rm -rf $S/Frameworks/{BHTwitter,CallessKit,BHTFFmpeg,PikoDenoise,libbhFLEX-lazy}.dylib $S/Extensions $S/Piko.bundle
  for d in signP signS; do (cd $J/$d && $R sign --pem-file /tmp/piko-cert.pem --team-name "$TEAM" --entitlements-xml-file /tmp/ent-rel.xml Payload/Twitter.app >/dev/null 2>&1); done
  rm -f ~/test/inferno/data/Twitter-abP.ipa ~/test/inferno/data/Twitter-abS.ipa
  (cd $J/signP && zip -q -r -y ~/test/inferno/data/Twitter-abP.ipa Payload)
  (cd $J/signS && zip -q -r -y ~/test/inferno/data/Twitter-abS.ipa Payload)
fi
: > $J/ab-piko.log; : > $J/ab-stock.log
for i in $(seq 1 $B); do
  for v in piko stock; do
    [ $((i % 2)) = 0 ] && v=$([ $v = piko ] && echo stock || echo piko)   # alternate which goes first
    f=$([ $v = piko ] && echo abP || echo abS)
    quit_app
    timeout 420 $H "timeout 400 ideviceinstaller install /mnt/data/Twitter-$f.ipa" 2>&1 | tail -1; $H 'pkill -x ideviceinstalle; true'; sleep 5
    [ $v = piko ] && [ -f ~/test/inferno/data/piko-set.plist ] && $H 'printf "put /mnt/data/piko-set.plist /Documents/piko-set.plist\nexit\n" | afcclient --documents com.atebits.Tweetie2 >/dev/null 2>&1'
    launch twitter; sleep 25; quit_app   # not counted
    $H "printf 'rm /Documents/piko-probe.log\nexit\n' | afcclient --documents com.atebits.Tweetie2 >/dev/null 2>&1"
    for k in $(seq 1 $M); do launch twitter && sleep 20; quit_app; done
    $H "rm -f /tmp/pp.log; printf 'get /Documents/piko-probe.log /tmp/pp.log\nexit\n' | afcclient --documents com.atebits.Tweetie2 >/dev/null 2>&1; cat /tmp/pp.log 2>/dev/null" >> $J/ab-$v.log
    echo "block $i $v: $(grep -c first_frame= $J/ab-$v.log) runs so far"
  done
done
python3 -I - $J/ab-piko.log $J/ab-stock.log <<'PY'
import re, statistics, sys
for p in sys.argv[1:]:
    rows = [dict(re.findall(r'(\w+)=(\d+)', l)) for l in open(p) if 'first_frame=' in l and 'scroll' not in l]
    rows = [{k: int(v) for k, v in r.items()} for r in rows]
    if not rows: print(p, 'no runs'); continue
    out = [f'{k} {statistics.mean(r[k] for r in rows):.0f}±{statistics.pstdev(r[k] for r in rows):.0f} med {statistics.median(r[k] for r in rows):.0f}'
           for k in ('dylib', 'launched', 'first_frame') if all(k in r for r in rows)]
    print(p.rsplit('/', 1)[-1], f'n={len(rows)}', ' | '.join(out))
PY
