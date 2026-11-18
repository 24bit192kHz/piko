# The Rust-core build

`build-rust.sh` builds the patched X 12.19.1 with the **Rust decision core**
(`core/`, `libpiko_core.so`) — the same options the phone build uses.

    ANDROID_NDK_HOME=~/test/android-sdk/ndk/28.2.13676358 ./build-rust.sh
    → X-12.19.1-piko-rust-arm64-v8a.apk

cargo (arm64-v8a) → the .so rides the patch bundle (`twitter/native/`) →
gradle → morphe CLI. The core patch writes it into the APK's
`lib/arm64-v8a/` stored and 16K-aligned like the app's own libraries
(`extractNativeLibs=false`).

## Verified (headless Waydroid, test account)

- **1:1 on real traffic.** With `piko_debug` on, every timeline entry runs
  through both the Rust verdict and the Java path and disagreements are
  logged (`core diff: …`). First run on live traffic found 42 — all the
  legacy home-timeline shapes the first version of the core didn't know
  (`content.content.tweetResult`, the `core.user_result` user union). After
  the fix: **0 disagreements** across home timeline scrolls, relaunch and a
  search. Real captured responses are now test fixtures (`core/tests/`).
- **The full functional pass** (`~/test/piko-x/headless/smoke.sh`):
  21/21 — timeline, Chat connects, no Grok, settings, the voice post
  (record → H.264+AAC with sound → attach → delete draft).
- **Waydroid, directional** (ARM via translation): cold start 706–1048 ms —
  the plus6 range from BENCH.md; PSS ≈ 620 MB vs 580 MB for the Java build.
  Real numbers need the phone (the .so adds 3.6 MB to the APK).
- **The fallback is real**: every patched class keeps the original Java
  path for an entry with no verdict (cache replays, or the library missing),
  sharing state with the core — behavior is identical by construction.

## The verdict path

    Jackson InputStream → PikoCore.preParse (one Rust pass over the response)
    → checkEntry: PikoCore.verdict(entryId) — one JNI lookup, no reflection
    → no verdict? → the original Java path decides.

The country database is the same `piko_countries.db`, owned by the core;
`CountryStore` keeps its API and forwards to it.

## Hardening and A/B (2026-11-18)

- Panics can't reach the app: `panic = "unwind"` and every JNI export runs in
  `catch_unwind` (a panic answers "no verdict", the Java path decides); the
  engine lock survives a poisoned state. `tests/robust.rs` feeds every fixture
  cut at 1000 points and with random byte flips: no panic.
- Only timelines are held in memory: `preParse` peeks the first 4 KiB for
  `"instructions"` / `"entryId"`; anything else streams through untouched. The
  body is read into one growable array (no extra copy), and the native side
  no longer copies it back.
- A/B in one APK (Waydroid): `adb shell setprop debug.piko.nocore 1` runs the
  Java path alone; `setprop debug.piko.debug 1` logs `PikoPerf` timings and runs
  the 1:1 check.

Waydroid (x86_64 host; the arm64 .so runs under translation, Java is JIT'd x86):

| run | cold start | PSS | decision time |
|---|---|---|---|
| Rust core | 832 ms | 704 MB | pass 16.6 ms/response (translated) |
| Java only | 827 ms | 727 MB | 80–104 µs/entry ≈ 2–2.5 ms/response |

0 core diffs over 178 entries, 0 crashes, smoke 21/21. Natively (desktop
x86_64, `cargo bench`) the pass takes 0.7–1.3 ms per 120–290 KB response, the
same order as the Java path's 2 ms: the gain is about 1 ms per timeline page,
off the UI thread. PSS differences are within run-to-run noise (700–780 MB).
