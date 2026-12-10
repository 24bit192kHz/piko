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
