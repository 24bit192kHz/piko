//! Which setting acted on which captured response: each response of an iOS capture (see replay.rs)
//! is rewritten with the phone's config, then once more with each enabled setting turned off (a
//! list setting emptied); a setting whose removal changes the output did something there.
//!
//!   cargo run --release --example attribute -- <capture dir>
//!
//! The replay first checks the output against the phone's hash, so what is shown is what the phone did.

use piko_core::api;
use std::collections::BTreeMap;

fn fnv(bytes: &[u8]) -> String {
    let mut h: u64 = 0xcbf29ce484222325;
    for b in bytes {
        h ^= *b as u64;
        h = h.wrapping_mul(0x100000001b3);
    }
    format!("{h:016x}")
}

fn entries(b: &[u8]) -> usize {
    let s = String::from_utf8_lossy(b);
    s.matches(r#""entryId":"#).count() + s.matches(r#""entry_id":"#).count()
}

fn main() {
    let dir = std::env::args().nth(1).expect("usage: attribute <capture dir>");
    let launch = std::path::Path::new(&dir).join("store-at-launch");
    let tmp = std::env::temp_dir().join(format!("piko-attr-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&tmp);
    std::fs::create_dir_all(&tmp).unwrap();
    if let Ok(rd) = std::fs::read_dir(&launch) {
        for f in rd.flatten() {
            std::fs::copy(f.path(), tmp.join(f.file_name())).unwrap();
        }
    }
    api::init(&tmp.join("piko_countries.db").to_string_lossy());
    let mut puts: Vec<serde_json::Value> = std::fs::read_to_string(std::path::Path::new(&dir).join("store-puts.jsonl"))
        .unwrap_or_default().lines().filter_map(|l| serde_json::from_str(l).ok()).collect();
    puts.sort_by_key(|p| p["t"].as_i64().unwrap_or(0));
    let mut next_put = 0;
    let mut metas: Vec<_> = std::fs::read_dir(&dir).unwrap().flatten().map(|e| e.path())
        .filter(|p| p.extension().is_some_and(|e| e == "json")).collect();
    metas.sort();
    // setting → (responses it changed, entries it removed, operations)
    let mut acted: BTreeMap<String, (usize, isize, BTreeMap<String, usize>)> = BTreeMap::new();
    let (mut same_as_phone, mut checked) = (0, 0);
    for m in &metas {
        let meta: serde_json::Value = serde_json::from_slice(&std::fs::read(m).unwrap()).unwrap();
        let body = std::fs::read(m.with_extension("body")).unwrap();
        // The countries the phone had learned before this response (as replay.rs).
        if let Some(t) = meta["t"].as_i64() {
            while next_put < puts.len() && puts[next_put]["t"].as_i64().unwrap_or(0) < t {
                let p = &puts[next_put];
                api::store_put(p["handle"].as_str().unwrap_or(""), p["country"].as_str(), p["accurate"].as_bool().unwrap_or(true), true);
                next_put += 1;
            }
        }
        let url = meta["url"].as_str().unwrap();
        let vars = meta["variables"].as_str();
        let op = url.split('?').next().unwrap().rsplit('/').next().unwrap().to_string();
        let config: serde_json::Value = serde_json::from_str(meta["config"].as_str().unwrap_or("{}")).unwrap_or_default();
        api::update_config(&config.to_string());
        let base = api::rewrite_request(url, vars, &body).0.unwrap_or_else(|| body.clone());
        if let Some(h) = meta["hash"].as_str() {
            checked += 1;
            if fnv(&base) == h { same_as_phone += 1; }
        }
        let Some(obj) = config.as_object() else { continue };
        for (k, v) in obj {
            let off = match v {
                serde_json::Value::Bool(true) => serde_json::Value::Bool(false),
                serde_json::Value::String(s) if !s.is_empty() => serde_json::Value::String(String::new()),
                serde_json::Value::Array(a) if !a.is_empty() => serde_json::Value::Array(vec![]),
                _ => continue,
            };
            let mut c = config.clone();
            c[k] = off;
            api::update_config(&c.to_string());
            let out = api::rewrite_request(url, vars, &body).0.unwrap_or_else(|| body.clone());
            if out != base {
                let e = acted.entry(k.clone()).or_default();
                e.0 += 1;
                e.1 += entries(&out) as isize - entries(&base) as isize;
                *e.2.entry(op.clone()).or_default() += 1;
            }
        }
        api::update_config(&config.to_string());
    }
    println!("{} responses, {checked} with the phone's hash, {same_as_phone} identical to the phone", metas.len());
    for (k, (n, removed, ops)) in &acted {
        let ops: Vec<String> = ops.iter().map(|(o, c)| format!("{o}×{c}")).collect();
        println!("{k:<40} changed {n:>3} responses, {removed:>4} entries  [{}]", ops.join(", "));
    }
}
