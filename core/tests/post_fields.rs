//! What Android's TweetInfo clears on X's parsed post (community note, "Promote"
//! button) the iOS rewrite clears in the response, only when the setting is on.

use piko_core::api;

#[test]
fn community_notes_and_promote_button() {
    let dir = std::env::temp_dir().join(format!("piko-postfields-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    api::init(dir.join("c.db").to_str().unwrap());
    let body = std::fs::read(concat!(env!("CARGO_MANIFEST_DIR"), "/tests/response-1.json")).unwrap();
    let has = |b: &[u8], k: &str| std::str::from_utf8(b).unwrap().contains(&format!("\"{k}\""));
    assert!(has(&body, "birdwatch_pivot") && has(&body, "quick_promote_eligibility"));
    let url = "https://api.x.com/graphql/q/HomeTimeline";
    let base = r#"{"hideAds":false,"hideWTF":false,"hideCTS":false,"hideCTJ":false,"hideDetailedPosts":false,"hideRBMK":false,"hidePinnedPosts":false,"hidePremiumPrompt":false,"hideTodaysNews":false,"hideExploreTrends":false,"hideExplorePostsForYou":false,"hidePaidPartnership":false,"hideAdLabel":false,"showFlags":false,"hideRepliesToHidden":false,"hideUnfollowedThreads":false,"hideWithheld":false,"countryBlockEnabled":false,"mutedWords":""}"#;

    api::update_config(base);
    api::update_config(r#"{"hideCommNotes":false,"hidePromoteButton":false}"#);
    let (out, _) = api::rewrite_request(url, None, &body);
    let b = out.as_deref().unwrap_or(&body);
    assert!(has(b, "birdwatch_pivot") && has(b, "quick_promote_eligibility"), "off: untouched");

    api::update_config(r#"{"hideCommNotes":true}"#);
    let (out, _) = api::rewrite_request(url, None, &body);
    let b = out.expect("notes hidden: body changes");
    assert!(!has(&b, "birdwatch_pivot") && has(&b, "quick_promote_eligibility"));
    assert!(!std::str::from_utf8(&b).unwrap().contains(r#""has_birdwatch_notes":true"#));

    api::update_config(r#"{"hideCommNotes":false,"hidePromoteButton":true}"#);
    let (out, _) = api::rewrite_request(url, None, &body);
    let b = out.expect("promote hidden: body changes");
    assert!(has(&b, "birdwatch_pivot") && !has(&b, "quick_promote_eligibility"));
    let _ = std::fs::remove_dir_all(&dir);
}
