//! X for iOS sends the same timelines with other key names (`entry_id` for
//! `entryId`, the item's `content` for `itemContent`, `promoted_metadata` for
//! `promotedMetadata`). Every captured Android response, re-spelled the iOS way,
//! must get the same verdicts and keep the same entries as the original.

use piko_core::api;
use serde_json::{Map, Value};

/// The Android response spelled the way X for iOS sends it.
fn to_ios(v: &Value) -> Value {
    match v {
        Value::Object(m) => {
            let mut out = Map::new();
            for (k, x) in m {
                let key = match k.as_str() {
                    "entryId" => "entry_id",
                    "itemContent" => "content",
                    "promotedMetadata" => "promoted_metadata",
                    "moduleItems" => "module_items",
                    other => other,
                };
                out.insert(key.to_string(), to_ios(x));
            }
            Value::Object(out)
        }
        Value::Array(a) => Value::Array(a.iter().map(to_ios).collect()),
        other => other.clone(),
    }
}

/// Every entry id left in a response, in order.
fn ids(v: &Value, out: &mut Vec<String>) {
    match v {
        Value::Object(m) => {
            for k in ["entryId", "entry_id"] {
                if let Some(Value::String(s)) = m.get(k) {
                    out.push(s.clone());
                }
            }
            m.values().for_each(|x| ids(x, out));
        }
        Value::Array(a) => a.iter().for_each(|x| ids(x, out)),
        _ => {}
    }
}

#[test]
fn ios_spelling_gets_the_android_verdicts() {
    let dir = std::env::temp_dir().join(format!("piko-iosschema-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    api::init(dir.join("c.db").to_str().unwrap());
    let spec: Value = serde_json::from_str(include_str!("../../spec/core-config.json")).unwrap();
    let mut cfg = Map::new();
    for e in spec["settings"].as_array().unwrap() {
        let key = e["core"].as_str().unwrap();
        let string_key = matches!(key, "allowAds" | "mutedQuotes" | "countryAllowed" | "mutedWords");
        cfg.insert(key.into(), if string_key { Value::from("") } else { Value::from(true) });
    }
    cfg.insert("mutedWords".into(), Value::from("the, rt"));
    api::update_config(&Value::Object(cfg).to_string());

    let fixtures = concat!(env!("CARGO_MANIFEST_DIR"), "/tests");
    let mut names: Vec<_> = std::fs::read_dir(fixtures).unwrap().flatten().map(|e| e.path())
        .filter(|p| p.extension().is_some_and(|e| e == "json")).collect();
    names.sort();
    let (mut compared, mut hidden_total) = (0, 0);
    for path in names {
        let body = std::fs::read(&path).unwrap();
        let Ok(android) = serde_json::from_slice::<Value>(&body) else { continue };
        let ios = serde_json::to_vec(&to_ios(&android)).unwrap();
        for url in ["https://api.x.com/graphql/q/HomeTimeline", "https://api.x.com/graphql/q/SearchTimeline"] {
            let (a_out, a_fx) = api::rewrite_request(url, None, &body);
            let (i_out, i_fx) = api::rewrite_request(url, None, &ios);
            let left = |out: &Option<Vec<u8>>, orig: &[u8]| {
                let v: Value = serde_json::from_slice(out.as_deref().unwrap_or(orig)).unwrap();
                let mut x = Vec::new();
                ids(&v, &mut x);
                x
            };
            let (a_left, i_left) = (left(&a_out, &body), left(&i_out, &ios));
            let mut all = Vec::new();
            ids(&android, &mut all);
            assert_eq!(a_left, i_left, "{}: entries kept differ", path.display());
            assert_eq!(a_out.is_some(), i_out.is_some(), "{}: changed differs", path.display());
            let logs = |fx: &Option<String>| {
                fx.as_deref().and_then(|s| serde_json::from_str::<Value>(s).ok())
                    .map(|v| v["logs"].clone()).unwrap_or(Value::Null)
            };
            assert_eq!(logs(&a_fx), logs(&i_fx), "{}: hidden-log differs", path.display());
            hidden_total += all.len() - a_left.len();
            compared += 1;
        }
    }
    assert!(compared > 0 && hidden_total > 0, "fixtures must exercise hiding ({compared} runs, {hidden_total} hidden)");
    let _ = std::fs::remove_dir_all(&dir);
}
