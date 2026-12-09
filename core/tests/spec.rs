//! spec/core-config.json is what both apps send the core (Android's generated
//! CoreConfig.java, iOS's PikoSettings.gen.m). Every key it names, and every
//! derived key, must be one the core reads: a misspelt key would be ignored
//! silently on both platforms.

use piko_core::config::Config;
use serde_json::Value;

fn changes(key: &str) -> bool {
    let base = format!("{:?}", Config::initial());
    let samples = ["true", "false", r#""Saudi Arabia, 123, @someone, word""#, "1234"];
    samples.iter().any(|v| {
        let json = format!(r#"{{"{key}":{v}}}"#);
        format!("{:?}", Config::initial().overlay(json.as_bytes())) != base
    })
}

#[test]
fn every_spec_key_is_read_by_the_core() {
    let spec: Value =
        serde_json::from_str(include_str!(concat!(env!("CARGO_MANIFEST_DIR"), "/../spec/core-config.json"))).unwrap();
    let mut keys: Vec<String> =
        spec["settings"].as_array().unwrap().iter().map(|e| e["core"].as_str().unwrap().to_string()).collect();
    keys.extend(spec["derived"].as_object().unwrap().keys().cloned());
    let unread: Vec<_> = keys.iter().filter(|k| !changes(k)).collect();
    assert!(unread.is_empty(), "keys the core ignores: {unread:?}");
    assert!(!changes("noSuchSetting"), "the check itself must be able to fail");
}
