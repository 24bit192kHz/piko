# Piko for iOS

The rules of Piko for Android on the iOS X app: hiding ads, promoted and suggested
modules, filtering by country (with flags), muted words and quotes, unfollowed
threads, withheld accounts, community notes and the "Promote" button. It runs next to [NeoFreeBird](https://github.com/NeoFreeBird/app),
which handles the look, downloads, login and the rest. Look-and-feel settings,
fonts included, are NeoFreeBird's (iOS keeps Apple's fonts unless you change them there).

It looks like the old Twitter: the build runs NeoFreeBird's own `rebrand.sh --twitter-branding`
with the icon pack its release workflow uses, so the app is named "Twitter", has the blue
bird icons, and NeoFreeBird defaults to Twitter's names ("Tweet", "Retweet"), the blue
launch screen and the blue bird in the top bar. Liquid Glass stays off (NeoFreeBird's default).

**Settings:** X's Settings (side menu → Settings and privacy) → **Piko**, the first row; long-pressing the bird at the top of Home opens it too. It is one screen, laid out like Piko for Android: its categories (Premium, Download, Ads, Native features, Misc, Customisation, Timeline, Logging, Backup, About), its rows in its order, and a search over all of them. NeoFreeBird is the engine underneath and has no screen of its own: an Android setting it does sits at that Android row (stored where NeoFreeBird reads it), and its other options are in the matching category under their NeoFreeBird page's name. A build without NeoFreeBird just has no such rows.

**One settings file for both apps:** Backup → Export writes Android's own backup JSON. NeoFreeBird's settings go in under the Android key when there is one (Android reads them as its own) and as `ios_<key>` otherwise (Android stores those untouched and hands them back in its own export). Import accepts the files of either app; Android's keys win over `ios_` ones.

## One source for both apps

| What | Written in | iOS gets it from |
|---|---|---|
| Every hide/keep decision, country store, muted words | `core/` (Rust) | `libpiko_core.a` through `core/include/piko_core.h` |
| Settings, defaults, the settings screen, all strings | the Android sources (`Settings.java`, `ScreenBuilder.java`, `strings.xml`) | `scripts/gen-platforms.py` → `Piko/generated/`, `Piko/layout/` |
| Which settings the core reads | `spec/core-config.json` | the same generator (Android `CoreConfig.java` too) |
| Which settings iOS shows | `spec/ios-supported.txt` | the same generator |
| How iOS covers every other Android setting | `spec/ios-parity.txt` | checked by the same generator |

Change a rule in `core/`, a setting or a string on the Android side, and both apps get
it on their next build: `build-rust.sh` (Android) and `ios/build-ios.sh` (iOS) both
regenerate first. `core/tests/` is the shared spec: `parity.rs` proves the iOS rewrite
keeps exactly what the Android verdicts keep, `spec.rs` that every config key is read,
`request.rs` the iOS per-request screens.

## Parity with Android

All 167 Android settings have an iOS answer in `spec/ios-supported.txt` or `spec/ios-parity.txt`,
and the generator refuses to build either app when a new Android setting has none:

| | count | |
|---|---|---|
| On the Piko screen (shared core, plus one profile hook) | 35 | ads, promoted/suggested modules, countries, flags, muted words/quotes, unfollowed threads, withheld, hidden-posts log, community notes, "Promote" button, "Followed by" on profiles, settings export/import/reset (Android's backup file, so settings move between the apps) |
| NeoFreeBird's own setting | 36 | downloads, view counts, poll results, link unshortening, reply sorting, Grok, undo… (`nfb:<key>`, keys checked against the NeoFreeBird release) |
| Done another way on iOS | 18 | Photos instead of folders, SideStore source instead of the updater, no fonts |
| Android plumbing | 31 | storage keys, section headers, X Android feature switches |
| Missing on iOS | 47 | `gap:` lines: reader mode, translator, custom tabs, voice notes, post menus, login token import/export… |

`core/examples/selftest_expected.rs` + `ios/build-ios.sh --selftest` make a test build that
replays 120 runs (10 captured responses × 4 settings sets × 3 screens) through the iOS hook's own
call at launch and compares each result with what the core answers on Linux, i.e. the Android
build's code (FNV-1a hash of the body, entry count, hidden-log count), plus per-response timings.
It shows PASS/FAIL in an alert and writes `Documents/piko-selftest.txt`. Never publish that build.

X for iOS spells the timeline keys differently (`entry_id`, the item's `content`,
`promoted_metadata`); `core/tests/ios_schema.rs` re-spells every captured Android response that
way and requires the same verdicts, kept entries and hidden-log.

**Live check on a device or emulator (dev build, local only: it carries your session):**

```sh
make -C ios/Piko FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=rootless PIKO_DEV=1
ios/dev-ipa.py ios/out/Piko-Twitter-*.ipa ios/Piko/.theos/obj/Piko.dylib x.com_cookies.txt <handle> dev.ipa
# sign + install dev.ipa, use the app, then pull Documents/piko-capture over USB:
#   afcclient --documents com.atebits.Tweetie2   (get -r /Documents/piko-capture …)
cargo run --release --example replay -- piko-capture     # from core/
```

The dev build signs in from the cookies export through NeoFreeBird's own login (for emulators
whose web views cannot load x.com/login), captures every response it rewrites with the result's
hash, the store at launch and every country it learns, and shares Documents. `replay` runs the
same responses through the Linux core with the same store timeline and reports any response
whose result differs from the phone's. On an emulated iPhone 11 (iOS 16.6, X 12.50) with a real
account: 66 of 66 responses equal (home, following, explore, search, posts, profile,
notifications), and turning "Hide promoted posts" off in the Piko screen kept the next page's ads.

`ios/android-check/run.sh <piko-capture> <replay-out>` then runs the same captured responses through
the Android app's own `libpiko_core.so` (arm64, `System.loadLibrary` in an app process, the JNI calls
the patched X app makes: store puts, config, screen, `nPreParse`, `nVerdict`, `nFlagFor`/`nRegionKind`)
on an Android emulator or device, and compares with what the iPhone did. On the capture above
(Android 14 emulator, arm64 translation): hidden entries equal in 66 of 66 responses (140 entries),
hidden-log reasons 66 of 66, name marks 82 equal and 0 different (regions: Android's icon, iOS's globe).

## Build

```sh
ios/build-ios.sh /path/to/decrypted-X.ipa   # X + NeoFreeBird (official release) + Piko
ios/build-ios.sh --nfb-ipa                  # NeoFreeBird's own sideloaded IPA + Piko
```

Needs Theos (`THEOS`, default `~/theos`), cyan, and the Rust target `aarch64-apple-ios`.
NeoFreeBird is never rebuilt: its official release is downloaded once per version
(`NFB_VERSION`, default 7.4.0) into `ios/.cache/`. The IPA lands in `ios/out/` and
`ios/altsource.json` gets a new version entry.

## Install (free Apple ID, no computer after setup)

1. **iloader** (official Linux AppImage/.deb) on a computer, iPhone by cable: sign in
   with a free Apple ID and install **SideStore**.
2. On the iPhone: Settings → Privacy & Security → **Developer Mode** on; Settings →
   General → VPN & Device Management → trust your Apple ID; install **LocalDevVPN**
   (SideStore uses it to refresh without a computer).
3. In SideStore → Sources → add the raw URL of `ios/altsource.json`
   (`https://raw.githubusercontent.com/<you>/piko/plus/ios/altsource.json`), then
   install Piko from it. Or open the `.ipa` from `ios/out/` in SideStore directly.
4. Shortcuts → Automation → every few days: *Refresh All* (SideStore). Free Apple IDs
   sign for 7 days and at most 3 apps.
5. Log in through NeoFreeBird's web login (X's own login screen fails on sideloaded
   builds: App Attest).

Versions: one release number for both apps, in `gradle.properties` (`version` and `plus`). Android is
released as `v<version>-plus.<plus>`; iOS gets version `<version>.<plus>` (`gen-platforms.py` writes it into
`Piko/control`, `--check` fails when it is stale) and is published under the same tag in piko-ios, with the new
`altsource.json`; SideStore and Piko's own update check show the update.

## How it works

- `Tweak.x` hooks `TNLResponseInfo -initWithFinalURLRequest:URLResponse:source:data:temporarySavedFile:`
  (the same point NeoFreeBird uses; the hooks chain). Every GraphQL response goes to
  `piko_rewrite_request`: hidden entries are removed before X parses them, and names get
  their country flag.
- The request names its screen: profile timelines (`Profile…Timeline`, by user id),
  bookmarks (`Bookmark…Timeline`) and conversations (`ConversationTimeline`: the focal post
  is never hidden by muting). Android reports the screen from its activities instead.
- Countries: the shared cache (x-posed-cache, with Android's batching and rate limits) and
  X's own "account based in" answers wherever X sends them (stored, and shared with the
  cache when "contribute" is on). Android also asks X directly; on iOS that switch is not shown.
- Settings live in the `piko` defaults suite under the Android keys and defaults
  (an Android settings export imports as is, and the other way round).

## Known differences from Android

- Rows already on screen are not re-hidden when a country arrives later; the next
  refresh applies it (Android re-checks visible rows).
- No Mute menu on posts yet (muted ids stay empty); muted words work.
- Not run on a device yet: built, linked and checked statically against X 12.50
  (hook target and selectors present in X 12.50's class dump). The self-test build is
  ready for the first device run.
