//! The iOS side of a response pass: the same verdicts the Android app applies
//! while X parses an entry, applied to the response itself before the app sees
//! it. Hidden entries leave `entries` / `moduleItems` / a module's `items`, and
//! (when flags are on) a known author's country flag follows their name, as the
//! Android app first showed it.

use serde_json::{Map, Value};

use crate::countries;
use crate::engine::{norm_handle, Engine};

/// The response without the hidden entries (and with flags), or `None` when
/// nothing changes (the original bytes are kept then).
pub fn without_hidden(body: &[u8], engine: &Engine) -> Option<Vec<u8>> {
    let hides = engine.verdicts.values().any(|h| *h);
    let flags = engine.config.show_flags && engine.db.is_some();
    let posts = engine.config.hide_comm_notes || engine.config.hide_promote_button;
    if !hides && !flags && !posts {
        return None;
    }
    let mut v: Value = serde_json::from_slice(body).ok()?;
    let mut changed = false;
    let mut ctx = Ctx { engine, changed: &mut changed, flags, countries: countries::Countries::new() };
    walk(&mut v, &mut ctx);
    if !changed {
        return None;
    }
    serde_json::to_vec(&v).ok()
}

struct Ctx<'a> {
    engine: &'a Engine,
    changed: &'a mut bool,
    flags: bool,
    countries: countries::Countries,
}

const LISTS: [&str; 4] = ["entries", "moduleItems", "module_items", "items"];

fn walk(v: &mut Value, ctx: &mut Ctx) {
    match v {
        Value::Object(m) => {
            for key in LISTS {
                if let Some(Value::Array(list)) = m.get_mut(key) {
                    let before = list.len();
                    list.retain(|item| !hidden(item, ctx.engine));
                    if list.len() != before {
                        *ctx.changed = true;
                    }
                }
            }
            if ctx.flags {
                flag_user(m, ctx);
            }
            post_fields(m, ctx);
            for (_, child) in m.iter_mut() {
                walk(child, ctx);
            }
        }
        Value::Array(a) => {
            for child in a.iter_mut() {
                walk(child, ctx);
            }
        }
        _ => {}
    }
}

/// What Android's TweetInfo clears on X's parsed post, cleared in the response:
/// the community note and the "Promote" button.
fn post_fields(m: &mut Map<String, Value>, ctx: &mut Ctx) {
    let c = &ctx.engine.config;
    if c.hide_comm_notes {
        if m.remove("birdwatch_pivot").is_some() {
            *ctx.changed = true;
        }
        if let Some(v @ Value::Bool(true)) = m.get_mut("has_birdwatch_notes") {
            *v = Value::Bool(false);
            *ctx.changed = true;
        }
    }
    if c.hide_promote_button && m.remove("quick_promote_eligibility").is_some() {
        *ctx.changed = true;
    }
}

fn hidden(item: &Value, engine: &Engine) -> bool {
    // X for Android sends entryId, X for iOS entry_id.
    item.get("entryId")
        .or_else(|| item.get("entry_id"))
        .and_then(Value::as_str)
        .is_some_and(|id| engine.verdicts.get(id) == Some(&true))
}

/// A user object (GraphQL `core.screen_name` + `core.name`, or `legacy.screen_name`
/// + `legacy.name`): its name gets the flag of the country the store knows for it.
fn flag_user(m: &mut Map<String, Value>, ctx: &mut Ctx) {
    let is_user = m.get("__typename").and_then(Value::as_str) == Some("User")
        || (m.contains_key("rest_id") && m.get("legacy").and_then(|l| l.get("screen_name")).is_some());
    if !is_user {
        return;
    }
    let handle = m
        .get("core")
        .and_then(|c| c.get("screen_name"))
        .or_else(|| m.get("legacy").and_then(|l| l.get("screen_name")))
        .and_then(Value::as_str)
        .and_then(norm_handle);
    let Some(handle) = handle else { return };
    let Some(country) = ctx.engine.db.as_ref().and_then(|db| db.peek_country(&handle)) else { return };
    let mark = match ctx.countries.flag_for(&country) {
        Some(f) => f,
        None => match ctx.countries.region_kind(&country) {
            Some(kind) => region_emoji(&kind).to_string(),
            None => return,
        },
    };
    for holder in ["core", "legacy"] {
        if let Some(Value::String(name)) = m.get_mut(holder).and_then(|h| h.get_mut("name")) {
            if !name.ends_with(&mark) {
                name.push(' ');
                name.push_str(&mark);
                *ctx.changed = true;
            }
        }
    }
}

/// The globe for a region (the Android app draws its own icon per region).
pub fn region_emoji(kind: &str) -> &'static str {
    match kind {
        countries::AFRICA | countries::EUROPE_NON_EU | countries::EU => "🌍",
        countries::AMERICAS | countries::LATIN_AMERICA | countries::NORTH_AMERICA => "🌎",
        countries::ASIA
        | countries::SOUTH_ASIA
        | countries::SOUTHEAST_ASIA
        | countries::CENTRAL_ASIA
        | countries::NORTH_ASIA
        | countries::WEST_ASIA
        | countries::EAST_ASIA
        | countries::OCEANIA => "🌏",
        _ => "🌐",
    }
}
