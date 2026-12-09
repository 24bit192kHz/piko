//! Android and iOS apply the same verdicts: Android drops an entry while X parses
//! it (`verdict`), iOS drops it from the response before the app parses it
//! (`rewrite`). On every captured response, the entries the rewrite keeps must
//! be exactly the entries the verdicts keep.

use piko_core::config::Config;
use piko_core::country_db::CountryDb;
use piko_core::engine::Engine;
use serde_json::Value;

fn entry_ids(v: &Value, out: &mut Vec<String>) {
    match v {
        Value::Object(m) => {
            if let Some(Value::String(id)) = m.get("entryId") {
                out.push(id.clone());
            }
            for child in m.values() {
                entry_ids(child, out);
            }
        }
        Value::Array(a) => a.iter().for_each(|c| entry_ids(c, out)),
        _ => {}
    }
}

fn fixtures() -> Vec<std::path::PathBuf> {
    let mut files: Vec<_> = std::fs::read_dir(concat!(env!("CARGO_MANIFEST_DIR"), "/tests"))
        .unwrap()
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| p.extension().is_some_and(|x| x == "json"))
        .collect();
    files.sort();
    files
}

fn engine_with_db(config: &str) -> Engine {
    let dir = std::env::temp_dir().join(format!("piko-parity-{}-{}", std::process::id(), config.len()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let db = CountryDb::open(dir.join("c.db").to_str().unwrap()).unwrap();
    Engine::new(Config::initial().overlay(config.as_bytes()), Some(db))
}

#[test]
fn rewrite_keeps_exactly_what_the_verdicts_keep() {
    let files = fixtures();
    assert!(!files.is_empty());
    let mut total_hidden = 0;
    // Settings that hide a lot, so the comparison has something to compare.
    for config in [r#"{}"#, r#"{"mutedWords":"the, و","showFlags":false}"#] {
        for path in &files {
            let body = std::fs::read(path).unwrap();
            let mut e = engine_with_db(config);
            e.pre_parse(&body);
            let before: Value = serde_json::from_slice(&body).unwrap();
            let mut ids = Vec::new();
            entry_ids(&before, &mut ids);
            let out = piko_core::rewrite::without_hidden(&body, &e);
            let after: Value = match &out {
                Some(b) => serde_json::from_slice(b).expect("rewritten body is valid JSON"),
                None => before.clone(),
            };
            let mut kept = Vec::new();
            entry_ids(&after, &mut kept);
            let expected: Vec<_> = ids.iter().filter(|id| e.verdicts.get(*id) != Some(&true)).cloned().collect();
            // A module that is itself hidden takes its items along; every other kept id must match.
            let hidden_modules: Vec<_> = ids.iter().filter(|id| e.verdicts.get(*id) == Some(&true)).collect();
            let expected: Vec<_> = expected
                .into_iter()
                .filter(|id| !hidden_modules.iter().any(|m| id.starts_with(&format!("{m}-"))))
                .collect();
            assert_eq!(kept, expected, "{} with {config}", path.display());
            total_hidden += ids.len() - kept.len();
        }
    }
    assert!(total_hidden > 0, "the fixtures and settings hid nothing: the test proves nothing");
}

#[test]
fn flags_follow_names_on_ios() {
    let body = br#"{"data":{"user":{"result":{"__typename":"User","rest_id":"1","core":{"screen_name":"Saudi","name":"Someone"},"legacy":{"name":"Someone","screen_name":"Saudi"}}}}}"#;
    let mut e = engine_with_db(r#"{"blockedCountries":""}"#);
    e.db.as_mut().unwrap().put_from_x("saudi", Some("Saudi Arabia"), true);
    e.pre_parse(body);
    let out = piko_core::rewrite::without_hidden(body, &e).expect("names changed");
    let v: Value = serde_json::from_slice(&out).unwrap();
    assert_eq!(v["data"]["user"]["result"]["core"]["name"], "Someone 🇸🇦");
    assert_eq!(v["data"]["user"]["result"]["legacy"]["name"], "Someone 🇸🇦");
    // Twice: no second flag.
    let again = piko_core::rewrite::without_hidden(&out, &e);
    assert!(again.is_none());
}
