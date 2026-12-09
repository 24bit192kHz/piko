//! Malformed and cut-off responses must never panic the pass (a panic in the app
//! would be caught at the JNI boundary, but the pass should not need that).

use piko_core::config::Config;
use piko_core::engine::Engine;

#[test]
fn truncated_and_corrupted_responses_do_not_panic() {
    let mut files: Vec<_> = std::fs::read_dir(concat!(env!("CARGO_MANIFEST_DIR"), "/tests"))
        .unwrap()
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| p.extension().is_some_and(|x| x == "json"))
        .collect();
    files.sort();
    assert!(!files.is_empty());
    let mut seed: u64 = 0x9E37_79B9_7F4A_7C15;
    let mut next = || {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        seed
    };
    for path in files {
        let body = std::fs::read(&path).unwrap();
        let mut engine = Engine::new(Config::initial(), None);
        // Every cut point near the start, then a spread over the whole body.
        let mut cuts: Vec<usize> = (0..body.len().min(600)).collect();
        for _ in 0..400 {
            cuts.push((next() as usize) % (body.len() + 1));
        }
        for cut in cuts {
            let _ = engine.pre_parse(&body[..cut]);
        }
        // Random byte flips (structure and UTF-8 broken anywhere).
        for _ in 0..200 {
            let mut b = body.clone();
            for _ in 0..8 {
                let i = (next() as usize) % b.len();
                b[i] = (next() & 0xFF) as u8;
            }
            let _ = engine.pre_parse(&b);
        }
    }
}
