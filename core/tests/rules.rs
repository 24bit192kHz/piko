//! The rules added on the plus branch after the core was first written, each on a
//! minimal response in X's GraphQL shape. Both apps run these decisions from the
//! core, so these tests are the spec for Android and iOS alike.

use piko_core::config::Config;
use piko_core::country_db::CountryDb;
use piko_core::engine::{Engine, Screen};

fn user(id: u64, handle: &str, extra: &str) -> String {
    format!(r#"{{"result":{{"__typename":"User","rest_id":"{id}","core":{{"screen_name":"{handle}"}},"legacy":{{{extra}}}}}}}"#)
}

fn tweet(id: u64, author: &str, text: &str, more: &str) -> String {
    format!(r#"{{"result":{{"__typename":"Tweet","rest_id":"{id}","core":{{"user_results":{author}}},"legacy":{{"full_text":"{text}"{more}}}}}}}"#)
}

fn entry(entry_id: &str, tweet: &str) -> String {
    format!(r#"{{"entryId":"{entry_id}","content":{{"entryType":"TimelineTimelineItem","itemContent":{{"itemType":"TimelineTweet","tweet_results":{tweet}}}}}}}"#)
}

fn timeline(entries: &[String]) -> Vec<u8> {
    format!(r#"{{"data":{{"home":{{"home_timeline_urt":{{"instructions":[{{"type":"TimelineAddEntries","entries":[{}]}}]}}}}}}}}"#, entries.join(",")).into_bytes()
}

fn db() -> CountryDb {
    let dir = std::env::temp_dir().join(format!("piko-rules-{}-{}", std::process::id(), rand_suffix()));
    std::fs::create_dir_all(&dir).unwrap();
    CountryDb::open(dir.join("c.db").to_str().unwrap()).unwrap()
}

fn rand_suffix() -> u128 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()
}

fn engine(config_json: &str) -> Engine {
    let mut d = db();
    d.put_from_x("yemeni", Some("Yemen"), true);
    d.put_from_x("saudi", Some("Saudi Arabia"), true);
    Engine::new(Config::initial().overlay(config_json.as_bytes()), Some(d))
}

fn hidden(e: &Engine, id: &str) -> bool {
    *e.verdicts.get(id).unwrap_or_else(|| panic!("no verdict for {id}"))
}

#[test]
fn muted_words_and_ids() {
    let mut e = engine(r#"{"mutedWords":"spoiler, الحوثي","mutedIds":"7"}"#);
    let a = user(1, "saudi", "");
    let fx = e.pre_parse(&timeline(&[
        entry("tweet-1", &tweet(1, &a, "big SPOILER here", "")),
        entry("tweet-2", &tweet(2, &a, "قال بالحوثي", "")),
        entry("tweet-3", &tweet(3, &a, "nothing", "")),
        entry("tweet-7", &tweet(7, &a, "nothing", "")),
    ]));
    assert!(hidden(&e, "tweet-1") && hidden(&e, "tweet-2") && !hidden(&e, "tweet-3") && hidden(&e, "tweet-7"));
    let reasons: Vec<_> = fx.logs.iter().map(|l| l.reason.as_str()).collect();
    assert_eq!(reasons, ["Muted word: spoiler", "Muted word: الحوثي", "Muted post"]);
    // A post whose page is open is never hidden by muting.
    e.open_posts.insert(1);
    e.pre_parse(&timeline(&[entry("tweet-1", &tweet(1, &a, "big SPOILER here", ""))]));
    assert!(!hidden(&e, "tweet-1"));
}

#[test]
fn muted_word_in_a_quote() {
    let mut e = engine(r#"{"mutedWords":"spoiler"}"#);
    let a = user(1, "saudi", "");
    let quoted = tweet(5, &a, "spoiler inside", "");
    let outer = format!(r#"{{"result":{{"rest_id":"6","core":{{"user_results":{a}}},"legacy":{{"full_text":"look"}},"quoted_status_result":{quoted}}}}}"#);
    let fx = e.pre_parse(&timeline(&[entry("tweet-6", &outer)]));
    assert!(hidden(&e, "tweet-6"));
    assert_eq!(fx.logs[0].reason, "Quote: Muted word: spoiler");
}

#[test]
fn country_filter_and_its_exceptions() {
    let y = user(2, "yemeni", "");
    let body = timeline(&[entry("tweet-10", &tweet(10, &y, "hi", ""))]);
    let mut e = engine("{}");
    e.pre_parse(&body);
    assert!(hidden(&e, "tweet-10"));
    // "Always show" list.
    let mut e = engine(r#"{"countryAllowed":"@Yemeni other"}"#);
    e.pre_parse(&body);
    assert!(!hidden(&e, "tweet-10"));
    // Their own profile.
    let mut e = engine("{}");
    e.screen = Screen::Profile { handle: Some("yemeni".into()), id: None };
    e.pre_parse(&body);
    assert!(!hidden(&e, "tweet-10"));
    // A profile opened by id, matched through the handles X sent earlier.
    let mut e = engine("{}");
    e.pre_parse(&body);
    e.screen = Screen::Profile { handle: None, id: Some(2) };
    e.pre_parse(&body);
    assert!(!hidden(&e, "tweet-10"));
    // Bookmarks: nothing hidden.
    let mut e = engine("{}");
    e.screen = Screen::Bookmarks;
    e.pre_parse(&body);
    assert!(!hidden(&e, "tweet-10"));
}

#[test]
fn followers_are_learned_and_exempt() {
    let fan = user(3, "yemeni", r#""followed_by":true"#);
    let mut e = engine("{}");
    let fx = e.pre_parse(&timeline(&[entry("tweet-11", &tweet(11, &fan, "hi", ""))]));
    assert!(fx.countries_changed);
    // Learned while reading this very post: the Java path notes the author first, too.
    assert!(!hidden(&e, "tweet-11"));
    let mut e2 = engine(r#"{"countryAllowFollowers":false}"#);
    e2.pre_parse(&timeline(&[entry("tweet-11", &tweet(11, &fan, "hi", ""))]));
    assert!(hidden(&e2, "tweet-11"));
}

#[test]
fn replies_on_their_authors_profile() {
    let y = user(2, "yemeni", "");
    let s = user(4, "saudi", "");
    let reply = tweet(20, &s, "@yemeni hi", r#","in_reply_to_status_id_str":"19","in_reply_to_screen_name":"yemeni""#);
    let body = timeline(&[entry("tweet-19", &tweet(19, &y, "post", "")), entry("tweet-20", &reply)]);
    let mut e = engine("{}");
    e.pre_parse(&body);
    assert!(hidden(&e, "tweet-20"));
    let mut e = engine("{}");
    e.screen = Screen::Profile { handle: Some("saudi".into()), id: None };
    e.pre_parse(&body);
    assert!(!hidden(&e, "tweet-20"));
}

#[test]
fn bookmarks_keep_paid_partnerships() {
    let a = user(1, "saudi", "");
    let paid = format!(r#"{{"result":{{"rest_id":"30","core":{{"user_results":{a}}},"legacy":{{"full_text":"x"}},"content_disclosure":{{"advertising_disclosure":{{"is_paid_promotion":true}}}}}}}}"#);
    let body = timeline(&[entry("tweet-30", &paid)]);
    let mut e = engine("{}");
    e.pre_parse(&body);
    assert!(hidden(&e, "tweet-30"));
    let mut e = engine("{}");
    e.screen = Screen::Bookmarks;
    e.pre_parse(&body);
    assert!(!hidden(&e, "tweet-30"));
}

#[test]
fn withheld_accounts_leave_lists() {
    let body = format!(
        r#"{{"data":{{"search":{{"timeline":{{"instructions":[{{"entries":[{{"entryId":"user-55","content":{{"itemContent":{{"user_results":{}}}}}}},{{"entryId":"user-56","content":{{"itemContent":{{"user_results":{}}}}}}}]}}]}}}}}}}}"#,
        user(55, "gone", r#""withheld_scope":"user""#),
        user(56, "fine", "")
    );
    let mut e = engine("{}");
    e.pre_parse(body.as_bytes());
    assert!(hidden(&e, "user-55") && !hidden(&e, "user-56"));
    let mut e = engine(r#"{"hideWithheld":false}"#);
    e.pre_parse(body.as_bytes());
    assert!(!hidden(&e, "user-55"));
}

fn conversation(id: &str, first_author: &str) -> String {
    let t1 = tweet(40, first_author, "start", "");
    let t2 = tweet(41, &user(9, "saudi", r#""following":true"#), "reply", "");
    format!(
        r#"{{"entryId":"{id}","content":{{"entryType":"TimelineTimelineModule","items":[{{"entryId":"{id}-tweet-40","item":{{"itemContent":{{"tweet_results":{t1}}}}}}},{{"entryId":"{id}-tweet-41","item":{{"itemContent":{{"tweet_results":{t2}}}}}}}]}}}}"#
    )
}

#[test]
fn threads_started_by_someone_you_dont_follow() {
    let stranger = user(8, "saudi", r#""following":false"#);
    let friend = user(9, "saudi", r#""following":true"#);
    let unknown = user(8, "saudi", "");
    let me = user(100, "me", r#""following":false"#);
    let body = timeline(&[
        conversation("home-conversation-1", &stranger),
        conversation("home-conversation-2", &friend),
        conversation("home-conversation-3", &unknown),
        conversation("home-conversation-4", &me),
    ]);
    let mut e = engine(r#"{"me":100}"#);
    let fx = e.pre_parse(&body);
    assert!(hidden(&e, "home-conversation-1"));
    assert!(!hidden(&e, "home-conversation-2"));
    assert!(!hidden(&e, "home-conversation-3"), "not known counts as followed");
    assert!(!hidden(&e, "home-conversation-4"), "your own posts count as followed");
    assert!(fx.logs.iter().any(|l| l.reason == "Thread started by someone you don't follow"));
    let mut e = engine(r#"{"me":100,"hideUnfollowedThreads":false}"#);
    e.pre_parse(&body);
    assert!(!hidden(&e, "home-conversation-1"));
}

/// X's own "about this account" answer (no timeline entries) is stored as X's
/// answer and reported so the app can share it with the cache.
#[test]
fn about_answers_are_learned() {
    let mut e = engine("{}");
    let body = br#"{"data":{"user_result_by_screen_name":{"result":{"__typename":"User","rest_id":"9","core":{"screen_name":"NewOne"},"about_profile":{"account_based_in":"India","location_accurate":false,"source":"Web"}}}}}"#;
    let fx = e.pre_parse(body);
    assert_eq!(fx.learned, vec![("newone".to_string(), "India".to_string(), false)]);
    assert!(fx.countries_changed);
    assert_eq!(e.db.as_mut().unwrap().country("newone").as_deref(), Some("India"));
    // Already known: still reported (the cache wants fresh answers), but nothing changed on screen.
    let fx = e.pre_parse(body);
    assert_eq!(fx.learned.len(), 1);
    assert!(!fx.countries_changed);
    // An empty answer teaches nothing.
    let fx = e.pre_parse(br#"{"data":{"user":{"result":{"core":{"screen_name":"x"},"about_profile":{"account_based_in":""}}}}}"#);
    assert!(fx.learned.is_empty());
}
