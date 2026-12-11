# Speed: Piko vs X + NeoFreeBird (2026-12-10)

Same IPA (X + NeoFreeBird), emulated iPhone (inferno). Baseline: `Piko.dylib` = PikoProbe.m alone
(`build-baseline.sh`). Piko: release Piko built with `make PIKO_PROBE=1`. `bench.sh VARIANT N` does
N cold launches and scrolls Home. Warm launches only (baseline n=4, Piko n=5), ms from process start, mean ± sd:

| mark | baseline | Piko | diff |
|---|---|---|---|
| dylib loaded | 1390 ± 280 | 1319 ± 98 | −5.1% |
| didFinishLaunching | 2821 ± 415 | 2630 ± 197 | −6.8% |
| first frame | 3866 ± 494 | 3682 ± 335 | −4.7% |
| Home shows posts | 7708 ± 855 | 7527 ± 532 | −2.4% |
| timeline load (posts − first frame) | 3842 ± 448 | 3845 ± 352 | +0.1% |

First launch after install: baseline 21590 ms to posts, Piko 19494 ms.

Core rewrite cost per response (on the device, dev capture): small responses 0.2–0.4 ms, HomeTimeline ~240 ms
on the emulator (host: ~2.3 ms warm); replay stays byte-identical (`cargo run --release --example replay`).

Limits: the baseline is X + NeoFreeBird, not stock X (stock X can't sign in on the emulator; login is
NeoFreeBird's web login). The emulator's display link is too slow to measure scroll frames/hitches.

## Against official X, and lazy FLEX (2026-12-11)

Official X can't stay signed in on the emulator: it shows NeoFreeBird's account signed out and its own
password login answers "Bitte fahre mit den offiziellen X-Apps fort" (X refuses re-signed copies). So it is
compared up to its first frame (the login screen), with Piko signed out too (`bench.sh stock`, `noflex`).
Warm launches, ms from process start:

| mark | official X | X + NFB | Piko (FLEX at launch) | Piko (lazy FLEX) |
|---|---|---|---|---|
| injected dylibs loaded | 785 | 1254 | 1324 | 998 |
| didFinishLaunching | 1844 | 2496 | 2572 | 2520 |
| first frame | 2735 | 3433 | 3494 | 3522 |
| posts on Home (signed in) | – | 7001 | 7099 | 7068 |
| main-thread busy during the scroll (20 s) | – | 16.5 s | 15.3 s | 12.5 s |
| passes over 50 ms during the scroll | – | 20 | 24 | 19 |

Signed out, Piko without FLEX reaches didFinishLaunching at 2372 ms and its first frame at 3297 ms, ~530 ms after
official X. Piko's own part is ~70 ms (Piko vs the probe-only dylib); the rest is NeoFreeBird (BHTwitter, its
hooks and CydiaSubstrate), which the iOS app needs for login and most of its features.

NeoFreeBird's FLEX inspector (2.8 MB, Debug mode) was loaded at every launch: ~300 ms of dylib loading. The IPA
now ships it as `libbhFLEX-lazy.dylib` and PikoLazyFlex.m loads it only in Debug mode (checked on the device:
switching Debug mode on brings up FLEX's toolbar as before). Scroll smoothness is measured as main-thread work
per run-loop pass (the emulator's display link is too slow to count frames): Piko does no more work than X +
NeoFreeBird while scrolling.

## Main-thread sampling and what came off it (2026-12-11)

`sampler/`: PikoSampler.dylib, loaded before every other injected dylib (`insert_first.py` adds its load command
ahead of zxPluginsInject in X's main binary), samples the main thread's stack every ~3 ms for 9 s from when it
loads and writes Documents/piko-sample.txt; `analyze.py` gives main-thread time per image and per injected
function (symbols from BHTwitter.dylib and an unstripped Piko build, `make STRIP=no`), `callees.py` one level down.
Emulated iPhone, second launch after install, 9 s window, main thread only:

| what | before | after | change |
|---|---|---|---|
| Piko opening its core (settings suite, country store, first config) | ~400 ms | 0 on main | PikoBridge.m: PikoOpen on a background queue; core calls wait for it (PikoCore.h) |
| NeoFreeBird's hidden WKWebView (web cookies/IDs) | 530–630 ms at 3.5–4.2 s, while Home loads | after the first Home page (+2 s) | PikoSpeed.x holds NeoFreeBird's WebHelperInFlight, then calls its prewarm |
| NeoFreeBird's `+[BHTSettings boolForKey:]` | 307 ms | 63 ms | PikoSpeed.x: answers kept until any defaults change |
| NeoFreeBird's download-leftover cleanup | 85 ms after launch | background, 10 s later | PikoSpeed.x |
| X's feature-switch reads through NeoFreeBird's 55 rules | ~149 µs/read | ~42 µs/read | PikoSwitches.x: keys no rule answers go to X's method directly (NeoFreeBird's __logos_orig) |
| Strings through NeoFreeBird's Post→Tweet rename | every lookup | first lookup per string | PikoSpeed.x: per-bundle cache of the final string |

Launch benchmark (`bench.sh`, signed in, warm launches, ms from process start, mean ± sd):

| mark | Piko 1.0.1 (n=5) | with these (n=4) |
|---|---|---|
| injected dylibs loaded | 1012 ± 36 | 1067 ± 66 |
| didFinishLaunching | 2427 ± 88 | 2487 ± 102 |
| first frame | 3308 ± 82 | 3436 ± 151 |
| posts on Home | 6762 ± 171 | 6199 ± 234 (−8.3%) |
| main thread busy, 20 s from launch with scrolling | 18030 ± 855 | 13461 ± 3203 (−25%) |

Up to the first frame nothing measurable changed: what is left before it is NeoFreeBird installing its ~200 hooks
(`_logosLocalInit`, ~110 ms: CydiaSubstrate and the ObjC runtime), zxPluginsInject (the sideload app-group fix,
~140 ms) and X's own work under NeoFreeBird's pass-through hooks. Official X (which can't sign in on the emulator)
reaches its first frame ~0.5 s sooner; from there on, Home's posts come 0.56 s sooner than with Piko 1.0.1.

### 2026-12-11: official X vs Piko 1.0.3-dev, back to back (`bench-fast.sh`, n=6 each)

Cold launches from the App Library, first launch after install left out, ms from process start (mean):

| mark | official X (probe only, no NeoFreeBird) | Piko (NeoFreeBird + Piko) |
|---|---|---|
| injected dylibs loaded | 724 | 957 |
| didFinishLaunching | 1747 | 2215 |
| first frame | 2525 | 2964 (+0.44 s) |
| didFinishLaunching → first frame | 778 | 749 |

After this round (system fonts without loading Chirp, the 27 MB denoiser split into a lazily loaded
PikoDenoise.dylib, Piko.dylib 2.3 MB) the whole remaining gap sits before didFinishLaunching: loading and
initialising NeoFreeBird's dylibs (BHTwitter, CydiaSubstrate, zxPluginsInject) and its ~200 hooks. From X's launch to
its first frame Piko is as fast as the official app. NeoFreeBird is used unmodified, so this part is not Piko's to cut.

### 2026-12-11 (night): official X vs Piko with the NeoFreeBird release rebuild (`bench-ab.sh 4 3`)

NeoFreeBird is now built from source with `ios/nfb/piko-fast.patch` (release build instead of its debug build,
FFmpeg in a lazily loaded BHTFFmpeg.dylib, no CydiaSubstrate, no zxPluginsInject: Piko does the sideload fix itself,
only on the app's own images). Both apps are installed in turn under one bundle ID in alternating blocks, so they see
the same host load. Official X can't use NeoFreeBird's cookie-login account on the emulator, so it runs signed out:
compare the start-up marks, not time to posts. Launches that stalled ~15 s in dyld (host stalls, both sides) and
duplicate log lines left out; n=4 Piko, n=3 official X (the emulator host was busy, so few runs survived).

| mark (median, ms) | official X (probe + sideload fix only) | Piko (dev build, NeoFreeBird + Piko) |
|---|---|---|
| injected dylibs loaded | 1491 | 1175 |
| didFinishLaunching | 4280 | 3583 |
| first frame | 5932 | 4682 |

Absolute times are higher than in the round above (busier host). The signed-out official app builds X's login screen
instead of Home, so this is no proof that Piko is faster, but the gap of the round above (+0.44 s before
didFinishLaunching) is gone: Piko no longer starts measurably slower than the official app.
