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
