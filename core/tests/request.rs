//! The iOS entry point (`api::rewrite_request`): the screen a request names
//! applies to its response alone.

use piko_core::api;

fn tweet_entry(entry_id: &str, id: u64, handle: &str, text: &str) -> String {
    format!(
        r#"{{"entryId":"{entry_id}","content":{{"entryType":"TimelineTimelineItem","itemContent":{{"itemType":"TimelineTweet","tweet_results":{{"result":{{"__typename":"Tweet","rest_id":"{id}","core":{{"user_results":{{"result":{{"__typename":"User","rest_id":"7","core":{{"screen_name":"{handle}"}},"legacy":{{}}}}}}}},"legacy":{{"full_text":"{text}"}}}}}}}}}}}}"#
    )
}

fn body(entries: &[String]) -> Vec<u8> {
    format!(r#"{{"data":{{"x":{{"instructions":[{{"type":"TimelineAddEntries","entries":[{}]}}]}}}}}}"#, entries.join(","))
        .into_bytes()
}

fn kept(out: &(Option<Vec<u8>>, Option<String>), original: &[u8], id: &str) -> bool {
    let b = out.0.as_deref().unwrap_or(original);
    std::str::from_utf8(b).unwrap().contains(&format!(r#""entryId":"{id}""#))
}

#[test]
fn a_request_names_its_screen() {
    let dir = std::env::temp_dir().join(format!("piko-request-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    api::init(dir.join("c.db").to_str().unwrap());
    api::update_config(r#"{"mutedWords":"spoiler","countryBlockEnabled":true,"blockedCountries":"Yemen","showFlags":false}"#);
    assert!(api::store_put("yemeni", Some("Yemen"), true, false));

    // A muted post: hidden on the home timeline…
    let b = body(&[tweet_entry("tweet-100", 100, "someone", "big spoiler here")]);
    let out = api::rewrite_request("https://api.x.com/graphql/q/HomeTimeline", Some("{}"), &b);
    assert!(!kept(&out, &b, "tweet-100"));
    // …kept as the focal post of its own conversation…
    let out = api::rewrite_request("https://api.x.com/graphql/q/ConversationTimeline", Some(r#"{"focalTweetId":"100"}"#), &b);
    assert!(kept(&out, &b, "tweet-100"));
    // …and that page does not leak into the next request.
    let out = api::rewrite_request("https://api.x.com/graphql/q/HomeTimeline", None, &b);
    assert!(!kept(&out, &b, "tweet-100"));

    // A blocked country: hidden on the home timeline, kept on that account's own profile.
    let b = body(&[tweet_entry("tweet-200", 200, "yemeni", "hello")]);
    let out = api::rewrite_request("https://api.x.com/graphql/q/HomeTimeline", None, &b);
    assert!(!kept(&out, &b, "tweet-200"));
    let out = api::rewrite_request("https://api.x.com/graphql/q/ProfileTimeline", Some(r#"{"userId":"7"}"#), &b);
    assert!(kept(&out, &b, "tweet-200"));
    // Bookmarks show everything.
    let out = api::rewrite_request("https://api.x.com/graphql/q/BookmarkTimeline", None, &b);
    assert!(kept(&out, &b, "tweet-200"));
}
