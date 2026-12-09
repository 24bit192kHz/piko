//! Replays responses captured on iOS (Piko → debug on: tmp/piko-capture) through the same core on a
//! computer: what was hidden, how long it took, and whether the result matches the phone's
//! (byte for byte when the capture has the phone's output hash, as dev builds write; else by length).
//!
//!   cargo run --release --example replay -- <capture dir> [store.db]
//!
//! A dev build's folder also holds the store as it was at launch (store-at-launch/) and every
//! country the phone learned afterwards (store-puts.jsonl, timed): the replay then starts from
//! that store and applies each country before the responses that came after it, so every
//! response meets the store the phone had.

use piko_core::api;
use std::time::Instant;

/// FNV-1a 64, as PikoBridge.m hashes the phone's output.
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
    let mut args = std::env::args().skip(1);
    let dir = args.next().expect("usage: replay <capture dir> [store.db]");
    let launch = std::path::Path::new(&dir).join("store-at-launch");
    let db = match args.next() {
        Some(db) => db,
        None if launch.join("piko_countries.db").exists() => {
            let tmp = std::env::temp_dir().join(format!("piko-replay-{}", std::process::id()));
            let _ = std::fs::remove_dir_all(&tmp);
            std::fs::create_dir_all(&tmp).unwrap();
            for f in std::fs::read_dir(&launch).unwrap().flatten() {
                std::fs::copy(f.path(), tmp.join(f.file_name())).unwrap();
            }
            tmp.join("piko_countries.db").to_string_lossy().into()
        }
        None => std::env::temp_dir().join("piko-replay.db").to_string_lossy().into(),
    };
    api::init(&db);
    let mut puts: Vec<serde_json::Value> = std::fs::read_to_string(std::path::Path::new(&dir).join("store-puts.jsonl"))
        .unwrap_or_default().lines().filter_map(|l| serde_json::from_str(l).ok()).collect();
    puts.sort_by_key(|p| p["t"].as_i64().unwrap_or(0));
    let mut next_put = 0;
    let mut metas: Vec<_> = std::fs::read_dir(&dir).unwrap().flatten().map(|e| e.path())
        .filter(|p| p.extension().is_some_and(|e| e == "json")).collect();
    metas.sort();
    let (mut config, mut mismatches, mut total_ns, mut phone_ns) = (String::new(), 0, 0u128, 0u128);
    for m in &metas {
        let meta: serde_json::Value = serde_json::from_slice(&std::fs::read(m).unwrap()).unwrap();
        let body = std::fs::read(m.with_extension("body")).unwrap();
        // The countries the phone had learned before this response.
        if let Some(t) = meta["t"].as_i64() {
            while next_put < puts.len() && puts[next_put]["t"].as_i64().unwrap_or(0) < t {
                let p = &puts[next_put];
                api::store_put(p["handle"].as_str().unwrap_or(""), p["country"].as_str(), p["accurate"].as_bool().unwrap_or(true), true);
                next_put += 1;
            }
        }
        let c = meta["config"].as_str().unwrap_or("{}");
        if c != config {
            api::update_config(c);
            config = c.to_string();
        }
        let url = meta["url"].as_str().unwrap();
        let t = Instant::now();
        let (out, fx) = api::rewrite_request(url, meta["variables"].as_str(), &body);
        // REPLAY_OUT=<dir>: each result and its side effects, for a closer look.
        if let Ok(o) = std::env::var("REPLAY_OUT") {
            let stem = m.file_stem().unwrap().to_string_lossy().to_string();
            let _ = std::fs::create_dir_all(&o);
            let _ = std::fs::write(format!("{o}/{stem}.out"), out.as_deref().unwrap_or(&body));
            let _ = std::fs::write(format!("{o}/{stem}.fx"), fx.as_deref().unwrap_or("{}"));
        }
        let ns = t.elapsed().as_nanos();
        total_ns += ns;
        phone_ns += meta["ns"].as_u64().unwrap_or(0) as u128;
        let after = out.as_deref().unwrap_or(&body);
        let same = match meta["hash"].as_str() {
            Some(h) => fnv(after) == h,
            None => after.len() as u64 == meta["out"].as_u64().unwrap_or(0),
        };
        if !same { mismatches += 1; }
        let op = url.split('?').next().unwrap().rsplit('/').next().unwrap();
        println!("{} {:<34} entries {:>3} → {:<3} {:>7.2} ms (phone {:>7.2} ms){}",
            m.file_stem().unwrap().to_string_lossy(), op, entries(&body), entries(after), ns as f64 / 1e6,
            meta["ns"].as_u64().unwrap_or(0) as f64 / 1e6, if same { "" } else { "  ≠ phone" });
    }
    println!("{} responses, {} differ from the phone; core {:.1} ms here, {:.1} ms on the phone",
        metas.len(), mismatches, total_ns as f64 / 1e6, phone_ns as f64 / 1e6);
}
