//! JNI surface for `app.morphe.extension.twitter.core.PikoCore`. Only compiled
//! for Android; the rest of the crate builds and tests on any host.

use std::sync::{OnceLock, RwLock};

use jni::objects::{JByteArray, JClass, JString};
use jni::sys::{jbyteArray, jint, jlong, jstring};
use jni::JNIEnv;

use crate::config::Config;
use crate::country_db::CountryDb;
use crate::engine::{CountryDecision, Engine, SideEffects};

/// The one core, created on first use and given the database once `nInit`
/// runs. Every JNI call takes the read lock for lookups, the write lock for a
/// response pass or a settings change.
fn core() -> &'static RwLock<Engine> {
    static CORE: OnceLock<RwLock<Engine>> = OnceLock::new();
    CORE.get_or_init(|| RwLock::new(Engine::new(Config::initial(), None)))
}

/// Runs a JNI call's body; a panic (a bug, or a response shape nobody expected) is
/// caught here and the call answers `default` (the Java path then decides), so it
/// can never unwind into the VM or take the app down.
fn guard<T, F: FnOnce() -> T + std::panic::UnwindSafe>(default: T, f: F) -> T {
    std::panic::catch_unwind(f).unwrap_or(default)
}

fn take_string<'a>(env: &mut JNIEnv<'a>, s: JString<'a>) -> Option<String> {
    env.get_string(&s).ok().map(|j| j.to_string_lossy().into_owned())
}

fn give_string(env: &mut JNIEnv, s: &str) -> Option<jstring> {
    env.new_string(s).ok().map(|j| j.into_raw())
}

/// A tiny JSON string escaper for the side-effect payload.
fn json_escape(s: &str, out: &mut String) {
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
}

/// Serializes the side effects the Java side must apply:
/// `{"logs":[["reason","user","text"],…],"lookups":["handle",…]}`.
fn side_effects_json(fx: &SideEffects) -> String {
    if fx.logs.is_empty() && fx.lookups.is_empty() {
        return String::new();
    }
    let mut out = String::with_capacity(256);
    out.push('{');
    if !fx.logs.is_empty() {
        out.push_str("\"logs\":[");
        for (i, log) in fx.logs.iter().enumerate() {
            if i > 0 {
                out.push(',');
            }
            out.push('[');
            json_escape(&log.reason, &mut out);
            out.push(',');
            match &log.username {
                Some(u) => json_escape(u, &mut out),
                None => out.push_str("null"),
            };
            out.push(',');
            match &log.text {
                Some(t) => json_escape(t, &mut out),
                None => out.push_str("null"),
            };
            out.push(']');
        }
        out.push(']');
    }
    if !fx.lookups.is_empty() {
        if !fx.logs.is_empty() {
            out.push(',');
        }
        out.push_str("\"lookups\":[");
        for (i, handle) in fx.lookups.iter().enumerate() {
            if i > 0 {
                out.push(',');
            }
            json_escape(handle, &mut out);
        }
        out.push(']');
    }
    out.push('}');
    out
}

// ---------------------------------------------------------------------- //
// JNI exports (app.morphe.extension.twitter.core.PikoCore)
// ---------------------------------------------------------------------- //

/// Opens the country database (the same `piko_countries.db` file the Java
/// original used) and makes it the engine's store.
#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nInit<'local>(
    mut env: JNIEnv<'local>,
    _class: JClass<'local>,
    db_path: JString<'local>,
) {
    guard((), std::panic::AssertUnwindSafe(move || {
        let Some(path) = take_string(&mut env, db_path) else { return };
        let Ok(db) = CountryDb::open(&path) else { return };
        let mut engine = core().write().unwrap_or_else(|e| e.into_inner());
        if engine.db.is_none() {
            engine.db = Some(db);
        }
    }))
}

/// A new settings snapshot from the Java side.
#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nUpdateConfig<'local>(
    mut env: JNIEnv<'local>,
    _class: JClass<'local>,
    json: JString<'local>,
) {
    guard((), std::panic::AssertUnwindSafe(move || {
        let Some(json) = take_string(&mut env, json) else { return };
        let mut engine = core().write().unwrap_or_else(|e| e.into_inner());
        engine.config = engine.config.overlay(json.as_bytes());
    }))
}

/// One pass over a raw response. Returns the side-effect JSON as bytes, or
/// null when the response held nothing to do.
#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nPreParse<'local>(
    mut env: JNIEnv<'local>,
    _class: JClass<'local>,
    body: JByteArray<'local>,
    length: jint,
) -> jbyteArray {
    guard(std::ptr::null_mut(), std::panic::AssertUnwindSafe(move || {
        // A direct view of the body while the pass runs (no JNI calls inside).
        let elements = match unsafe { env.get_array_elements(&body, jni::objects::ReleaseMode::NoCopyBack) } {
            Ok(elements) => elements,
            Err(_) => return std::ptr::null_mut(),
        };
        let bytes: &[u8] = unsafe {
            std::slice::from_raw_parts(elements.as_ptr() as *const u8, (length.max(0) as usize).min(elements.len()))
        };
        let result: Option<Vec<u8>> = {
            let mut engine = core().write().unwrap_or_else(|e| e.into_inner());
            let fx = engine.pre_parse(bytes);
            drop(elements);
            if fx.logs.is_empty() && fx.lookups.is_empty() {
                None
            } else {
                Some(side_effects_json(&fx).into_bytes())
            }
        };
        match result {
            Some(json) => match env.byte_array_from_slice(&json) {
                Ok(arr) => arr.into_raw(),
                Err(_) => std::ptr::null_mut(),
            },
            None => std::ptr::null_mut(),
        }
    }))
}

/// 0 = keep the entry, 1 = hide it, 2 = no verdict (the Java path decides).
#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nVerdict<'local>(
    mut env: JNIEnv<'local>,
    _class: JClass<'local>,
    entry_id: JString<'local>,
) -> jint {
    guard(2, std::panic::AssertUnwindSafe(move || {
        let Some(id) = take_string(&mut env, entry_id) else { return 2 };
        let engine = core().read().unwrap_or_else(|e| e.into_inner());
        match engine.verdicts.get(&id) {
            Some(false) => 0,
            Some(true) => 1,
            None => 2,
        }
    }))
}

/// The country hide reason for a handle: null when the author is not blocked,
/// the empty string when the country is unknown (the Java side requests a
/// lookup then), else the reason.
#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nCountryHideReason<'local>(
    mut env: JNIEnv<'local>,
    _class: JClass<'local>,
    handle: JString<'local>,
) -> jstring {
    guard(std::ptr::null_mut(), std::panic::AssertUnwindSafe(move || {
        let Some(handle) = take_string(&mut env, handle) else { return std::ptr::null_mut() };
        let mut engine = core().write().unwrap_or_else(|e| e.into_inner());
        match engine.country_decision(Some(&handle)) {
            CountryDecision::Hide(reason) => {
                give_string(&mut env, &reason).unwrap_or(std::ptr::null_mut())
            }
            CountryDecision::Keep => std::ptr::null_mut(),
            CountryDecision::Unknown => give_string(&mut env, "").unwrap_or(std::ptr::null_mut()),
        }
    }))
}

/// The known country of a handle (for the flag decoration), or null.
#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nCountryOf<'local>(
    mut env: JNIEnv<'local>,
    _class: JClass<'local>,
    handle: JString<'local>,
) -> jstring {
    guard(std::ptr::null_mut(), std::panic::AssertUnwindSafe(move || {
        let Some(handle) = take_string(&mut env, handle) else { return std::ptr::null_mut() };
        let mut engine = core().write().unwrap_or_else(|e| e.into_inner());
        let country = engine.db.as_mut().and_then(|db| db.country(&handle));
        match country {
            Some(c) => give_string(&mut env, &c).unwrap_or(std::ptr::null_mut()),
            None => std::ptr::null_mut(),
        }
    }))
}

/// The flag emoji for a country name (or the EU flag for a European region).
#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nFlagFor<'local>(
    mut env: JNIEnv<'local>,
    _class: JClass<'local>,
    country: JString<'local>,
) -> jstring {
    guard(std::ptr::null_mut(), std::panic::AssertUnwindSafe(move || {
        let Some(country) = take_string(&mut env, country) else { return std::ptr::null_mut() };
        let mut engine = core().write().unwrap_or_else(|e| e.into_inner());
        match engine.countries.flag_for(&country) {
            Some(f) => give_string(&mut env, &f).unwrap_or(std::ptr::null_mut()),
            None => std::ptr::null_mut(),
        }
    }))
}

/// The region kind for an account that hides its country, or null.
#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nRegionKind<'local>(
    mut env: JNIEnv<'local>,
    _class: JClass<'local>,
    country: JString<'local>,
) -> jstring {
    guard(std::ptr::null_mut(), std::panic::AssertUnwindSafe(move || {
        let Some(country) = take_string(&mut env, country) else { return std::ptr::null_mut() };
        let mut engine = core().write().unwrap_or_else(|e| e.into_inner());
        match engine.countries.region_kind(&country) {
            Some(k) => give_string(&mut env, &k).unwrap_or(std::ptr::null_mut()),
            None => std::ptr::null_mut(),
        }
    }))
}

// --- CountryStore facade (the Java class keeps its exact public API) --- //

/// `CountryStore.putFromX`: X's own answer. Returns whether the known country
/// changed.
#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nStorePutFromX<'local>(
    mut env: JNIEnv<'local>,
    _class: JClass<'local>,
    handle: JString<'local>,
    country: JString<'local>,
    accurate: jni::sys::jboolean,
) -> jni::sys::jboolean {
    guard(0, std::panic::AssertUnwindSafe(move || {
        let Some(handle) = take_string(&mut env, handle) else { return 0 };
        let country = take_string(&mut env, country);
        let mut engine = core().write().unwrap_or_else(|e| e.into_inner());
        match engine.db.as_mut() {
            Some(db) => db.put_from_x(&handle, country.as_deref(), accurate != 0) as jni::sys::jboolean,
            None => 0,
        }
    }))
}

/// `CountryStore.putFromCloud`: the shared cache's answer.
#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nStorePutFromCloud<'local>(
    mut env: JNIEnv<'local>,
    _class: JClass<'local>,
    handle: JString<'local>,
    country: JString<'local>,
    accurate: jni::sys::jboolean,
) -> jni::sys::jboolean {
    guard(0, std::panic::AssertUnwindSafe(move || {
        let Some(handle) = take_string(&mut env, handle) else { return 0 };
        let country = take_string(&mut env, country);
        let mut engine = core().write().unwrap_or_else(|e| e.into_inner());
        match engine.db.as_mut() {
            Some(db) => {
                db.put_from_cloud(&handle, country.as_deref(), accurate != 0) as jni::sys::jboolean
            }
            None => 0,
        }
    }))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nStoreMarkXAsked<'local>(
    mut env: JNIEnv<'local>,
    _class: JClass<'local>,
    handle: JString<'local>,
) {
    guard((), std::panic::AssertUnwindSafe(move || {
        let Some(handle) = take_string(&mut env, handle) else { return };
        let mut engine = core().write().unwrap_or_else(|e| e.into_inner());
        if let Some(db) = engine.db.as_mut() {
            db.mark_x_asked(&handle);
        }
    }))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nStoreMarkContributed<'local>(
    mut env: JNIEnv<'local>,
    _class: JClass<'local>,
    handle: JString<'local>,
    country: JString<'local>,
) {
    guard((), std::panic::AssertUnwindSafe(move || {
        let Some(handle) = take_string(&mut env, handle) else { return };
        let country = take_string(&mut env, country).unwrap_or_default();
        let mut engine = core().write().unwrap_or_else(|e| e.into_inner());
        if let Some(db) = engine.db.as_mut() {
            db.mark_contributed(&handle, &country);
        }
    }))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nStoreNeedsCloud<'local>(
    mut env: JNIEnv<'local>,
    _class: JClass<'local>,
    handle: JString<'local>,
    now: jlong,
) -> jni::sys::jboolean {
    guard(0, std::panic::AssertUnwindSafe(move || {
        let Some(handle) = take_string(&mut env, handle) else { return 0 };
        let mut engine = core().write().unwrap_or_else(|e| e.into_inner());
        match engine.db.as_mut() {
            Some(db) => db.needs_cloud(&handle, now) as jni::sys::jboolean,
            None => 0,
        }
    }))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nStoreNeedsX<'local>(
    mut env: JNIEnv<'local>,
    _class: JClass<'local>,
    handle: JString<'local>,
    now: jlong,
) -> jni::sys::jboolean {
    guard(0, std::panic::AssertUnwindSafe(move || {
        let Some(handle) = take_string(&mut env, handle) else { return 0 };
        let mut engine = core().write().unwrap_or_else(|e| e.into_inner());
        match engine.db.as_mut() {
            Some(db) => db.needs_x(&handle, now) as jni::sys::jboolean,
            None => 0,
        }
    }))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nStoreCount(
    _env: JNIEnv,
    _class: JClass,
) -> jint {
    guard(0, std::panic::AssertUnwindSafe(move || {
        let engine = core().read().unwrap_or_else(|e| e.into_inner());
        engine.db.as_ref().map(|db| db.count()).unwrap_or(0)
    }))
}

/// `CountryStore.get`: the record as JSON
/// (`{"co":…,"src":…,"acc":…,"cq":…,"xq":…,"xa":…,"ct":…,"cco":…}`), or null
/// when the handle was never seen.
#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nStoreGet<'local>(
    mut env: JNIEnv<'local>,
    _class: JClass<'local>,
    handle: JString<'local>,
) -> jstring {
    guard(std::ptr::null_mut(), std::panic::AssertUnwindSafe(move || {
        let Some(handle) = take_string(&mut env, handle) else { return std::ptr::null_mut() };
        let mut engine = core().write().unwrap_or_else(|e| e.into_inner());
        let Some(rec) = engine.db.as_mut().and_then(|db| db.get(&handle)) else {
            return std::ptr::null_mut();
        };
        let mut out = String::with_capacity(96);
        out.push_str("{\"co\":");
        json_opt(&rec.country, &mut out);
        out.push_str(",\"src\":");
        json_opt(&rec.source, &mut out);
        out.push_str(",\"acc\":");
        out.push_str(&(rec.accurate as u8).to_string());
        out.push(',');
        out.push_str("\"cq\":");
        out.push_str(&rec.cloud_asked_at.to_string());
        out.push(',');
        out.push_str("\"xq\":");
        out.push_str(&rec.x_asked_at.to_string());
        out.push(',');
        out.push_str("\"xa\":");
        out.push_str(&rec.x_answered_at.to_string());
        out.push(',');
        out.push_str("\"ct\":");
        out.push_str(&rec.contributed_at.to_string());
        out.push_str(",\"cco\":");
        json_opt(&rec.contributed_country, &mut out);
        out.push('}');
        give_string(&mut env, &out).unwrap_or(std::ptr::null_mut())
    }))
}

fn json_opt(s: &Option<String>, out: &mut String) {
    match s {
        Some(s) => json_escape(s, out),
        None => out.push_str("null"),
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nStoreClear(
    _env: JNIEnv,
    _class: JClass,
) {
    guard((), std::panic::AssertUnwindSafe(move || {
        let mut engine = core().write().unwrap_or_else(|e| e.into_inner());
        if let Some(db) = engine.db.as_mut() {
            db.clear();
        }
    }))
}

// --- Shared state with the Java fallback path --- //

#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nIsHidden(
    _env: JNIEnv,
    _class: JClass,
    id: jlong,
) -> jni::sys::jboolean {
    guard(0, std::panic::AssertUnwindSafe(move || {
        let mut engine = core().write().unwrap_or_else(|e| e.into_inner());
        engine.is_hidden(id) as jni::sys::jboolean
    }))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nQuotedOf(
    _env: JNIEnv,
    _class: JClass,
    id: jlong,
) -> jlong {
    guard(0, std::panic::AssertUnwindSafe(move || {
        let mut engine = core().write().unwrap_or_else(|e| e.into_inner());
        engine.quoted_of(id).unwrap_or(0)
    }))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nRememberHidden(
    _env: JNIEnv,
    _class: JClass,
    id: jlong,
) {
    guard((), std::panic::AssertUnwindSafe(move || {
        let mut engine = core().write().unwrap_or_else(|e| e.into_inner());
        engine.remember_hidden(id);
    }))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nRememberQuote(
    _env: JNIEnv,
    _class: JClass,
    id: jlong,
    quoted_id: jlong,
) {
    guard((), std::panic::AssertUnwindSafe(move || {
        let mut engine = core().write().unwrap_or_else(|e| e.into_inner());
        engine.remember_quote(id, quoted_id);
    }))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_app_morphe_extension_twitter_core_PikoCore_nIsQuoteMuted(
    _env: JNIEnv,
    _class: JClass,
    quoted_id: jlong,
) -> jni::sys::jboolean {
    guard(0, std::panic::AssertUnwindSafe(move || {
        let engine = core().read().unwrap_or_else(|e| e.into_inner());
        engine.is_quote_muted(quoted_id) as jni::sys::jboolean
    }))
}
