//! Writes the on-device parity self-test (ios/selftest.json): the captured
//! responses, the settings to run them under, the countries to seed, and what
//! the core on this machine (the Android build's code) answers for each run.
//! The iOS test build replays the same runs through `piko_rewrite_request` and
//! compares: equal fingerprints = the iOS app hides, keeps and flags exactly
//! what the Android app does.
//!
//!   cargo run --release --example selftest_expected -- <out.json>

use piko_core::api;
use serde_json::{json, Map, Value};

/// FNV-1a 64: the same few lines on both sides (PikoSelfTest.m).
fn fnv(bytes: &[u8]) -> String {
    let mut h: u64 = 0xcbf29ce484222325;
    for b in bytes {
        h ^= *b as u64;
        h = h.wrapping_mul(0x100000001b3);
    }
    format!("{h:016x}")
}

fn handles(v: &Value, out: &mut Vec<String>) {
    match v {
        Value::Object(m) => {
            if m.get("__typename").and_then(|t| t.as_str()) == Some("User") {
                let h = m
                    .get("core")
                    .and_then(|c| c.get("screen_name"))
                    .or_else(|| m.get("legacy").and_then(|l| l.get("screen_name")));
                if let Some(Value::String(h)) = h {
                    if !out.contains(&h.to_lowercase()) {
                        out.push(h.to_lowercase());
                    }
                }
            }
            m.values().for_each(|c| handles(c, out));
        }
        Value::Array(a) => a.iter().for_each(|c| handles(c, out)),
        _ => {}
    }
}

fn first_user_id(v: &Value) -> Option<String> {
    match v {
        Value::Object(m) => {
            if m.get("__typename").and_then(|t| t.as_str()) == Some("User") {
                if let Some(Value::String(id)) = m.get("rest_id") {
                    return Some(id.clone());
                }
            }
            m.values().find_map(first_user_id)
        }
        Value::Array(a) => a.iter().find_map(first_user_id),
        _ => None,
    }
}

fn main() {
    let out = std::env::args().nth(1).expect("usage: selftest_expected <out.json>");
    let dir = concat!(env!("CARGO_MANIFEST_DIR"), "/tests");
    let mut names: Vec<String> = std::fs::read_dir(dir)
        .unwrap()
        .filter_map(|e| e.ok())
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|n| n.ends_with(".json"))
        .collect();
    names.sort();

    // Every key both apps send (spec/core-config.json), so no run inherits another's settings.
    let spec: Value = serde_json::from_str(include_str!(concat!(env!("CARGO_MANIFEST_DIR"), "/../spec/core-config.json"))).unwrap();
    let mut base = Map::new();
    for e in spec["settings"].as_array().unwrap() {
        let key = e["core"].as_str().unwrap();
        let string_key = matches!(key, "allowAds" | "mutedQuotes" | "countryAllowed" | "mutedWords");
        base.insert(key.into(), if string_key { json!("") } else { json!(true) });
    }
    base.insert("countryBlockEnabled".into(), json!(false));
    base.insert("blockedCountries".into(), json!(""));
    base.insert("mutedIds".into(), json!(""));
    base.insert("me".into(), json!(0));
    let with = |over: Value| {
        let mut m = base.clone();
        for (k, v) in over.as_object().unwrap() {
            m.insert(k.clone(), v.clone());
        }
        Value::Object(m).to_string()
    };
    let configs = vec![
        ("all-on", with(json!({}))),
        ("countries", with(json!({"countryBlockEnabled": true, "blockedCountries": "India, Israel, Yemen, South Asia, West Asia, Africa", "countryAllowFollowers": false}))),
        ("muted", with(json!({"mutedWords": "the, و, rt", "showFlags": false}))),
        ("all-off", {
            let mut m = Map::new();
            for (k, v) in &base {
                m.insert(k.clone(), if v.is_boolean() { json!(false) } else { v.clone() });
            }
            Value::Object(m).to_string()
        }),
    ];

    // Countries for the authors in the captures: every fifth one from each list.
    let mut all_handles = Vec::new();
    let mut bodies = Vec::new();
    for n in &names {
        let body = std::fs::read(format!("{dir}/{n}")).unwrap();
        if let Ok(v) = serde_json::from_slice::<Value>(&body) {
            handles(&v, &mut all_handles);
        }
        bodies.push(body);
    }
    let countries = ["India", "Saudi Arabia", "Israel", "United States", "Nigeria"];
    let seeds: Vec<(String, String)> = all_handles
        .iter()
        .enumerate()
        .map(|(i, h)| (h.clone(), countries[i % countries.len()].to_string()))
        .collect();

    let db_dir = std::env::temp_dir().join(format!("piko-selftest-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&db_dir);
    std::fs::create_dir_all(&db_dir).unwrap();
    api::init(db_dir.join("selftest.db").to_str().unwrap());
    for (h, c) in &seeds {
        api::store_put(h, Some(c), true, false);
    }

    let mut runs = Vec::new();
    let mut times: Vec<(String, f64)> = Vec::new();
    for (cname, cjson) in &configs {
        api::update_config(cjson);
        for (n, body) in names.iter().zip(&bodies) {
            let v: Option<Value> = serde_json::from_slice(body).ok();
            let uid = v.as_ref().and_then(first_user_id).unwrap_or_else(|| "1".into());
            for (url, vars) in [
                ("https://api.x.com/graphql/q/HomeTimeline".to_string(), None),
                ("https://api.x.com/graphql/q/ProfileTimeline".to_string(), Some(format!(r#"{{"userId":"{uid}"}}"#))),
                ("https://api.x.com/graphql/q/BookmarkTimeline".to_string(), None),
            ] {
                let t0 = std::time::Instant::now();
                let (new_body, effects) = api::rewrite_request(&url, vars.as_deref(), body);
                times.push((cname.to_string(), t0.elapsed().as_secs_f64() * 1000.0));
                let result = new_body.as_deref().unwrap_or(body);
                let logs = effects
                    .as_deref()
                    .and_then(|e| serde_json::from_str::<Value>(e).ok())
                    .and_then(|e| e["logs"].as_array().map(|a| a.len()))
                    .unwrap_or(0);
                runs.push(json!({
                    "config": cname, "fixture": n, "url": url, "variables": vars,
                    "changed": new_body.is_some(), "hash": fnv(result), "logs": logs,
                    "entries": memchr::memmem::find_iter(result, b"\"entryId\"").count(),
                }));
            }
        }
    }
    let _ = std::fs::remove_dir_all(&db_dir);

    for (cname, _) in &configs {
        let mut t: Vec<f64> = times.iter().filter(|(c, _)| c == cname).map(|(_, t)| *t).collect();
        t.sort_by(|a, b| a.partial_cmp(b).unwrap());
        eprintln!("{cname:>9}: median {:.2} ms, max {:.2} ms per response", t[t.len() / 2], t[t.len() - 1]);
    }
    let changed = runs.iter().filter(|r| r["changed"] == true).count();
    let doc = json!({
        "configs": configs.iter().map(|(n, c)| json!({"name": n, "json": c})).collect::<Vec<_>>(),
        "seeds": seeds,
        "fixtures": names,
        "runs": runs,
    });
    std::fs::write(&out, serde_json::to_string(&doc).unwrap()).unwrap();
    eprintln!("{} runs ({changed} changed the body), {} seeded countries -> {out}", doc["runs"].as_array().unwrap().len(), seeds.len());
}
