# piko-core — the Rust decision core

`libpiko_core.so`, written into the patched APK by the **Rust decision core**
patch and loaded by the extension's `app.morphe.extension.twitter.core.PikoCore`.

## What it replaces

The original decision path runs while X parses each timeline entry:
`checkEntry` → `takeEntryTweet` → `SponsoredPosts.shouldHide` → a walk of the
parsed model objects through reflection (a synchronized field cache, a field
read per hop, a regex per line of text), plus the country store, the mutes and
the entry-id string rules — per entry, on every response.

The core computes the same decisions in one pass over the raw response bytes,
before X parses them:

```
Jackson InputStream (the site "Log server response" hooks)
  → PikoCore.preParse: one Rust pass over the whole response
      · every entry and module item gets a verdict (entryId → keep/hide)
      · the ad rules, the "Allow ads from" list, the blocked countries, the
        mutes, quote chains and replies-to-hidden, exactly in the Java order
      · hidden-log entries and unknown-author lookups are handed back to Java
  → X parses the response as before (a replay of the same bytes)
  → checkEntry: one JNI lookup per entry, no reflection
```

The country database is the same `piko_countries.db` file the Java store used
(same schema, same retry windows), now owned by the core; `CountryStore`
keeps its exact public API and forwards to it.

## Exactly like the original, by construction

- **No verdict → the Java path decides.** A timeline replayed from a cache, or
  the library failing to load, falls back to the original code (still compiled
  in, unchanged), so behavior is identical in every case.
- **Shared state.** The hidden-post memory, the quote map and the hidden log
  are shared between the two paths (the fallback writes through the core), so
  a decision made either way sticks.
- **The 1:1 check.** With the `piko_debug` preference on, `checkEntry` runs both
  paths for every entry and logs any disagreement (`core diff: …`), on real
  traffic. Tests: `cd core && cargo test` (the decision fixtures mirror the
  Java rules, including Java's `String.split` semantics, which were verified
  against the JVM).

## Layout

- `scanner.rs` — byte-level JSON walker: values nobody needs are skipped at
  memory speed; the few fields a decision needs borrow straight out of the
  response. No tree, no second parse.
- `engine.rs` — the decisions, ported rule-for-rule from
  `TimelineEntry.isEntryIdRemove` / `SponsoredPosts.shouldHide` /
  `CountryFilter.hideReason`, in the same order with the same side effects.
- `countries.rs` — the flag table, region kinds and the blocked-countries
  matching (`Countries.java`; Control Panel for Twitter's semantics).
- `country_db.rs` — the handle → country store (same file, schema and caches as
  the Java `CountryStore`).
- `lru.rs` — access-ordered LRU map, mirroring the Java originals'
  `LinkedHashMap(accessOrder=true)` caps.
- `config.rs` — the settings snapshot the extension pushes on every preference
  change (it computes the effective values exactly as the static blocks did).
- `jni_api.rs` — the surface `PikoCore.java` calls.

## Building

`../build-rust.sh` builds this crate for `arm64-v8a` first and copies the
library into the patch bundle (`patches/src/main/resources/twitter/native/`),
where the **Rust decision core** patch picks it up and writes it to the APK's
`lib/arm64-v8a/` like the app's own libraries.
