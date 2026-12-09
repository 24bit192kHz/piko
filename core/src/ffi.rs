//! C surface for the iOS tweak (`include/piko_core.h`): the same calls as the
//! Android JNI surface, over `api`. Strings are UTF-8, NUL-terminated; every
//! string or buffer the core returns is freed with `piko_free_string` /
//! `piko_free_bytes`. No call can unwind into the app: a panic answers the
//! "nothing to do" value.

use std::ffi::{c_char, CStr, CString};

use crate::api;
use crate::engine::Screen;

unsafe fn str_arg<'a>(p: *const c_char) -> Option<&'a str> {
    if p.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(p) }.to_str().ok()
}

fn give(s: Option<String>) -> *mut c_char {
    match s.and_then(|s| CString::new(s).ok()) {
        Some(c) => c.into_raw(),
        None => std::ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn piko_free_string(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) });
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn piko_free_bytes(p: *mut u8, len: usize) {
    if !p.is_null() {
        drop(unsafe { Vec::from_raw_parts(p, len, len) });
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn piko_init(db_path: *const c_char) {
    api::guard((), || {
        if let Some(p) = unsafe { str_arg(db_path) } {
            api::init(p);
        }
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn piko_update_config(json: *const c_char) {
    api::guard((), || {
        if let Some(j) = unsafe { str_arg(json) } {
            api::update_config(j);
        }
    })
}

/// kind: 0 other, 1 bookmarks, 2 profile (handle and/or id).
#[unsafe(no_mangle)]
pub extern "C" fn piko_set_screen(kind: i32, handle: *const c_char, id: i64) {
    api::guard((), || api::set_screen(kind, unsafe { str_arg(handle) }, id))
}

#[unsafe(no_mangle)]
pub extern "C" fn piko_set_open_posts(ids: *const i64, n: usize) {
    api::guard((), || {
        let ids = if ids.is_null() || n == 0 { &[][..] } else { unsafe { std::slice::from_raw_parts(ids, n) } };
        api::set_open_posts(ids);
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn piko_follower_count() -> i32 {
    api::guard(0, api::follower_count)
}

/// Hands a rewrite's result to C: `*out_body` / `*out_len` (free with
/// `piko_free_bytes`) and `*out_effects` (free with `piko_free_string`).
fn hand_out(
    result: (Option<Vec<u8>>, Option<String>),
    out_body: *mut *mut u8,
    out_len: *mut usize,
    out_effects: *mut *mut c_char,
) -> i32 {
    let (new_body, effects) = result;
    if !out_effects.is_null() {
        unsafe { *out_effects = give(effects) };
    }
    match new_body {
        Some(mut v) if !out_body.is_null() && !out_len.is_null() => {
            v.shrink_to_fit();
            let mut v = std::mem::ManuallyDrop::new(v);
            unsafe {
                *out_len = v.len();
                *out_body = v.as_mut_ptr();
            }
            1
        }
        _ => 0,
    }
}

fn clear_outs(out_body: *mut *mut u8, out_effects: *mut *mut c_char) {
    if !out_body.is_null() {
        unsafe { *out_body = std::ptr::null_mut() };
    }
    if !out_effects.is_null() {
        unsafe { *out_effects = std::ptr::null_mut() };
    }
}

/// One pass over a response body. Returns 1 when the body changed: `*out_body`
/// / `*out_len` then hold the new body (free with `piko_free_bytes`). Side
/// effects (JSON, see `api::side_effects_json`) go to `*out_effects` when not
/// NULL (free with `piko_free_string`); NULL when there are none.
#[unsafe(no_mangle)]
pub extern "C" fn piko_rewrite(
    body: *const u8,
    len: usize,
    out_body: *mut *mut u8,
    out_len: *mut usize,
    out_effects: *mut *mut c_char,
) -> i32 {
    clear_outs(out_body, out_effects);
    if body.is_null() || len == 0 {
        return 0;
    }
    api::guard(0, || {
        let bytes = unsafe { std::slice::from_raw_parts(body, len) };
        hand_out(api::rewrite(bytes), out_body, out_len, out_effects)
    })
}

/// `piko_rewrite` for one GraphQL request: `url` is the request URL (its
/// operation names the screen: a profile timeline, bookmarks, a conversation
/// whose focal post muting never hides), `variables` its variables JSON or NULL.
#[unsafe(no_mangle)]
pub extern "C" fn piko_rewrite_request(
    url: *const c_char,
    variables: *const c_char,
    body: *const u8,
    len: usize,
    out_body: *mut *mut u8,
    out_len: *mut usize,
    out_effects: *mut *mut c_char,
) -> i32 {
    clear_outs(out_body, out_effects);
    if body.is_null() || len == 0 {
        return 0;
    }
    api::guard(0, || {
        let bytes = unsafe { std::slice::from_raw_parts(body, len) };
        let url = unsafe { str_arg(url) }.unwrap_or("");
        hand_out(api::rewrite_request(url, unsafe { str_arg(variables) }, bytes), out_body, out_len, out_effects)
    })
}

/// 0 keep, 1 hide, 2 no verdict.
#[unsafe(no_mangle)]
pub extern "C" fn piko_verdict(entry_id: *const c_char) -> i32 {
    api::guard(2, || unsafe { str_arg(entry_id) }.map_or(2, api::verdict))
}

/// The country decision for a handle: NULL keep, "" unknown (a lookup is
/// queued), else the reason. `screen_kind` < 0: the current screen.
#[unsafe(no_mangle)]
pub extern "C" fn piko_country_hide_reason(
    handle: *const c_char,
    screen_kind: i32,
    profile: *const c_char,
    profile_id: i64,
) -> *mut c_char {
    api::guard(std::ptr::null_mut(), || {
        let Some(h) = (unsafe { str_arg(handle) }) else { return std::ptr::null_mut() };
        let screen: Option<Screen> =
            (screen_kind >= 0).then(|| api::screen_of(screen_kind, unsafe { str_arg(profile) }, profile_id));
        give(api::country_hide_reason_on(h, screen))
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn piko_country_of(handle: *const c_char) -> *mut c_char {
    api::guard(std::ptr::null_mut(), || give(unsafe { str_arg(handle) }.and_then(api::country_of)))
}

#[unsafe(no_mangle)]
pub extern "C" fn piko_flag_for(country: *const c_char) -> *mut c_char {
    api::guard(std::ptr::null_mut(), || give(unsafe { str_arg(country) }.and_then(api::flag_for)))
}

#[unsafe(no_mangle)]
pub extern "C" fn piko_region_kind(country: *const c_char) -> *mut c_char {
    api::guard(std::ptr::null_mut(), || give(unsafe { str_arg(country) }.and_then(api::region_kind)))
}

/// Muting's hide reason for a post (text and id) at render time, or NULL.
#[unsafe(no_mangle)]
pub extern "C" fn piko_muted_reason(text: *const c_char, id: i64) -> *mut c_char {
    api::guard(std::ptr::null_mut(), || give(api::muted_reason(unsafe { str_arg(text) }, id)))
}

/// X's (or the shared cache's) answer for a handle: `source` 0 = X, 1 = cache.
/// `country` NULL = it knows none. Returns whether the stored country changed.
#[unsafe(no_mangle)]
pub extern "C" fn piko_store_put(handle: *const c_char, country: *const c_char, accurate: bool, source: i32) -> bool {
    api::guard(false, || {
        let Some(h) = (unsafe { str_arg(handle) }) else { return false };
        api::store_put(h, unsafe { str_arg(country) }, accurate, source == 1)
    })
}

/// Whether a handle should be asked about now: `source` 0 = X, 1 = shared cache.
#[unsafe(no_mangle)]
pub extern "C" fn piko_store_needs(handle: *const c_char, source: i32, now_ms: i64) -> bool {
    api::guard(false, || unsafe { str_arg(handle) }.is_some_and(|h| api::store_needs(h, source == 1, now_ms)))
}

#[unsafe(no_mangle)]
pub extern "C" fn piko_store_mark_asked(handle: *const c_char, source: i32, at_ms: i64) {
    api::guard((), || {
        if let Some(h) = unsafe { str_arg(handle) } {
            api::store_mark_asked(h, source == 1, at_ms);
        }
    })
}
