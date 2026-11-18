//! The decision engine: one pass over a raw timeline response produces the
//! same keep/hide verdict per entry that the Java path computes while X parses
//! the entry, with the same side effects (quote bookkeeping, hidden-post
//! memory, hidden-log entries, country lookup requests).
//!
//! The Java path stays compiled in as the fallback for entries the Rust side
//! has no verdict for (a timeline replayed from a cache, or the library
//! missing), so behavior is identical by construction.

use std::collections::{HashMap, HashSet};

use crate::config::Config;
use crate::countries::{ad_label_regex, Countries};
use crate::country_db::CountryDb;
use crate::lru::LruMap;
use crate::scanner::{java_split, JStr, Value, Walker};

/// One post as the engine needs it, extracted from the raw response JSON.
#[derive(Debug, Default, Clone)]
pub struct TweetView {
    pub id: Option<i64>,
    pub username: Option<String>,
    pub paid_promotion: Option<bool>,
    pub text: Option<String>,
    pub reply_to_id: Option<i64>,
    pub reply_to_handle: Option<String>,
    pub quoted: Option<Box<TweetView>>,
    pub reposted: Option<Box<TweetView>>,
}

/// A hidden-log entry, applied by the Java `HiddenPostsLog` exactly as its own
/// path would record it.
#[derive(Debug, Clone)]
pub struct LogEntry {
    pub reason: String,
    pub username: Option<String>,
    pub text: Option<String>,
}

/// What one response pass produced besides verdicts.
#[derive(Debug, Default)]
pub struct SideEffects {
    pub logs: Vec<LogEntry>,
    pub lookups: Vec<String>,
}

/// The country decision for a handle, mirroring `CountryFilter.hideReason`:
/// the blocked-country reason, or `Unknown` (a lookup gets queued) when the
/// country is not known yet, or `Keep`.
pub enum CountryDecision {
    Hide(String),
    Keep,
    Unknown,
}

pub struct Engine {
    pub config: Config,
    pub countries: Countries,
    pub db: Option<CountryDb>,
    /// entryId → hide? Verdicts survive across responses; the map is cleared
    /// whole when it grows past the cap, so a replayed old entry falls back to
    /// the Java path (still the same decision).
    pub verdicts: HashMap<String, bool>,
    /// id → the post it quotes (LRU 20k, as the Java original).
    pub quotes: LruMap<i64, i64>,
    /// Posts hidden here (LRU 20k, as the Java original).
    pub hidden: LruMap<i64, ()>,
    /// Module ids whose "Posts For You" items were hidden (persistent, as the
    /// Java static set).
    pub posts_for_you_modules: HashSet<String>,
    /// Handles whose country is unknown and that a post has just shown (the
    /// Java path calls `CountryLookup.request` for each; deduplicated).
    lookups: HashSet<String>,
}

const VERDICT_CAP: usize = 100_000;
const QUOTES_CAP: usize = 20_000;
const HIDDEN_CAP: usize = 20_000;

impl Engine {
    pub fn new(config: Config, db: Option<CountryDb>) -> Engine {
        Engine {
            config,
            countries: Countries::new(),
            db,
            verdicts: HashMap::new(),
            quotes: LruMap::new(QUOTES_CAP),
            hidden: LruMap::new(HIDDEN_CAP),
            posts_for_you_modules: HashSet::new(),
            lookups: HashSet::new(),
        }
    }

    // ------------------------------------------------------------------ //
    // Response pre-pass
    // ------------------------------------------------------------------ //

    /// Walks a response and publishes a verdict for every entry it carries.
    /// Returns the side effects the Java side must apply (log entries and
    /// lookup requests), in the order the Java path would produce them.
    pub fn pre_parse(&mut self, body: &[u8]) -> SideEffects {
        let mut fx = SideEffects::default();
        if !Walker::mentions_entries(body) {
            return fx;
        }
        let mut w = Walker::new(body);
        let _ = walk_any(&mut w, self, &mut fx);
        if self.verdicts.len() > VERDICT_CAP {
            self.verdicts.clear();
        }
        fx.lookups = self.lookups.drain().collect();
        fx
    }

    // ------------------------------------------------------------------ //
    // Decisions (the Java original's order)
    // ------------------------------------------------------------------ //

    /// `TimelineEntry.isEntryIdRemove`: the string rules on the entry id.
    /// `tweet` is the entry's shown post (`None` for a module or non-tweet
    /// entry, exactly what `takeEntryTweet` leaves for it). Some `String`
    /// describing which rule fired, or `None` to keep.
    pub fn entry_id_reason(
        &mut self,
        entry_id: &str,
        tweet: Option<&TweetView>,
        fx: &mut SideEffects,
    ) -> Option<String> {
        let parts = java_split(entry_id, b'-');
        if parts.is_empty() {
            return None;
        }
        let first = parts[0];
        if first != "cursor" && first != "Guide" && !first.starts_with("semantic_core") {
            // Ads from accounts on the "Allow ads from" list are kept.
            let remove_ads = self.config.hide_ads && !self.is_ad_allowed(tweet);
            if (entry_id.contains("promoted") || (first == "conversationthread" && parts.len() == 3))
                && remove_ads
            {
                self.log_promoted(tweet, fx);
                return Some("Promoted".into());
            }
            if (first == "superhero" || first == "eventsummary") && self.config.hide_ads {
                return Some("superhero/eventsummary".into());
            }
            if entry_id.contains("rtb") && remove_ads {
                self.log_promoted(tweet, fx);
                return Some("Promoted".into());
            }
            if first.starts_with("tweetdetail") && self.config.hide_detailed_posts {
                return Some("tweetdetail".into());
            }
            if first == "bookmarked" && self.config.hide_rbmk {
                return Some("bookmarked".into());
            }
            if entry_id.starts_with("community-to-join") && self.config.hide_ctj {
                return Some("community-to-join".into());
            }
            if entry_id.starts_with("who-to-follow") && self.config.hide_wtf {
                return Some("who-to-follow".into());
            }
            if entry_id.starts_with("who-to-subscribe") && self.config.hide_cts {
                return Some("who-to-subscribe".into());
            }
            if entry_id.starts_with("pinned-tweets") && self.config.hide_pinned_posts {
                return Some("pinned-tweets".into());
            }
            if entry_id.starts_with("messageprompt-") && self.config.hide_premium_prompt {
                return Some("messageprompt".into());
            }
            if (entry_id.starts_with("main-event-") || first == "pivot") && self.config.hide_ads {
                return Some("main-event/pivot".into());
            }
            if first == "toptabsrpusermodule" && self.config.hide_top_people_search {
                return Some("top-people".into());
            }
            if entry_id.starts_with("stories") && self.config.hide_todays_news {
                return Some("stories".into());
            }
            if (first == "trend" || first == "trends") && self.config.hide_explore_trends {
                return Some("trend".into());
            }
            if self.config.hide_explore_posts_for_you {
                // Explore's "Posts For You" items: "tweet-<module>-tweet-<post>"
                // (all digits), parsed before the module entry "tweet-<module>".
                if parts.len() == 4
                    && first == "tweet"
                    && parts[2] == "tweet"
                    && !parts[1].is_empty()
                    && parts[1].bytes().all(|b| b.is_ascii_digit())
                    && !parts[3].is_empty()
                    && parts[3].bytes().all(|b| b.is_ascii_digit())
                {
                    self.posts_for_you_modules.insert(parts[1].to_string());
                    return Some("posts-for-you".into());
                }
                if first == "tweet"
                    && parts.len() == 2
                    && self.posts_for_you_modules.remove(parts[1])
                {
                    return Some("posts-for-you".into());
                }
            }
        }
        None
    }

    fn log_promoted(&mut self, tweet: Option<&TweetView>, fx: &mut SideEffects) {
        let (username, text) = match tweet {
            Some(t) => (t.username.clone(), t.text.clone()),
            None => (None, None),
        };
        fx.logs.push(LogEntry {
            reason: "Promoted".into(),
            username,
            text,
        });
    }

    /// Whether the post's author is on the "Allow ads from" list.
    pub fn is_ad_allowed(&self, tweet: Option<&TweetView>) -> bool {
        match tweet {
            Some(t) => match &t.username {
                Some(u) => self.config.allow_list.contains(&u.to_lowercase()),
                None => false,
            },
            None => false,
        }
    }

    /// The shown post and the quote it carries, as `takeEntryTweet` derives
    /// them: a repost shows its original (the post the original quotes counts
    /// as the quote); otherwise the post itself, with its own quote.
    fn shown_and_quoted(outer: &TweetView) -> (Option<&TweetView>, Option<&TweetView>) {
        if outer.quoted.is_some() {
            return (Some(outer), outer.quoted.as_deref());
        }
        if let Some(original) = &outer.reposted {
            return (Some(original), original.quoted.as_deref());
        }
        (Some(outer), None)
    }

    /// `SponsoredPosts.shouldHide`: the reason a shown post (and the quote it
    /// carries) must leave the timeline, or `None` to keep it.
    pub fn should_hide(
        &mut self,
        shown: &TweetView,
        quoted: Option<&TweetView>,
        fx: &mut SideEffects,
    ) -> Option<String> {
        let ads_hiding = self.config.hide_paid_partnership || self.config.hide_ad_label;
        let mut reason = if ads_hiding { self.ad_reason(shown) } else { None };
        if reason.is_none() {
            if let CountryDecision::Hide(r) = self.country_decision(shown.username.as_deref()) {
                reason = Some(r);
            }
        }
        if reason.is_none() {
            if let Some(q) = quoted {
                let mut q_reason = if ads_hiding { self.ad_reason(q) } else { None };
                if q_reason.is_none() {
                    if let CountryDecision::Hide(r) = self.country_decision(q.username.as_deref()) {
                        q_reason = Some(r);
                    }
                }
                if let Some(r) = q_reason {
                    // "Quoted " with the reason's first character lowercased.
                    let mut decap = String::with_capacity(r.len() + 7);
                    decap.push_str("Quoted ");
                    let mut chars = r.chars();
                    if let Some(c) = chars.next() {
                        decap.extend(c.to_lowercase());
                        decap.push_str(chars.as_str());
                    }
                    reason = Some(decap);
                }
            }
        }
        if let (Some(id), Some(quoted_id)) = (shown.id, quoted.and_then(|q| q.id)) {
            self.quotes.insert(id, quoted_id);
        }
        if reason.is_none() {
            if let Some(quoted_id) = quoted.and_then(|q| q.id) {
                if self.config.muted_quotes.contains(&quoted_id) {
                    reason = Some("Quote of a muted post".into());
                }
            }
        }
        if reason.is_none() {
            reason = self.reply_reason(shown);
        }
        if reason.is_some() {
            if let Some(id) = shown.id {
                self.hidden.insert(id, ());
            }
            fx.logs.push(LogEntry {
                reason: reason.clone().unwrap_or_default(),
                username: shown.username.clone(),
                text: shown.text.clone(),
            });
        }
        reason
    }

    /// `SponsoredPosts.adReason`: "Paid partnership" or "Ad label", after the
    /// allow-list check. `None` when the post is not a hidden kind of ad.
    fn ad_reason(&mut self, tweet: &TweetView) -> Option<String> {
        if self.is_ad_allowed(Some(tweet)) {
            return None;
        }
        if self.config.hide_paid_partnership && tweet.paid_promotion == Some(true) {
            return Some("Paid partnership".into());
        }
        if self.config.hide_ad_label && self.has_ad_label(tweet) {
            return Some("Ad label".into());
        }
        None
    }

    /// A line that is nothing but an ad word, decorated with non-letters.
    fn has_ad_label(&self, tweet: &TweetView) -> bool {
        let Some(text) = &tweet.text else { return false };
        for line in text.split('\n') {
            if ad_label_regex().is_match(line.trim()) {
                return true;
            }
        }
        false
    }

    /// `CountryFilter.hideReason` minus the UI side effects: the blocked
    /// country reason, queueing a lookup for an unknown author. A missing
    /// handle or an empty blocked list keeps the post and requests nothing,
    /// exactly as the Java original.
    pub fn country_decision(&mut self, handle: Option<&str>) -> CountryDecision {
        let Some(handle) = handle else { return CountryDecision::Keep };
        if self.config.blocked_countries.is_empty() || !self.config.country_block_enabled {
            return CountryDecision::Keep;
        }
        let country = match &mut self.db {
            Some(db) => db.country(handle),
            None => None,
        };
        let Some(country) = country else {
            self.lookups.insert(handle.to_string());
            return CountryDecision::Unknown;
        };
        if self.countries.is_blocked(&country, &self.config.blocked_countries) {
            CountryDecision::Hide(format!("Account based in {country}"))
        } else {
            CountryDecision::Keep
        }
    }

    /// `SponsoredPosts.replyReason`: replies to hidden posts go too.
    fn reply_reason(&mut self, tweet: &TweetView) -> Option<String> {
        if !self.config.hide_replies_to_hidden {
            return None;
        }
        if let Some(parent_id) = tweet.reply_to_id {
            if self.hidden.contains(&parent_id) {
                return Some("Reply to a hidden post".into());
            }
        }
        if let Some(parent_handle) = &tweet.reply_to_handle {
            if !self.config.allow_list.contains(&parent_handle.to_lowercase()) {
                if let CountryDecision::Hide(why) = self.country_decision(Some(parent_handle)) {
                    return Some(format!("Reply to @{parent_handle} ({why})"));
                }
            }
        }
        None
    }

    // ------------------------------------------------------------------ //
    // JNI-facing state helpers
    // ------------------------------------------------------------------ //

    pub fn is_hidden(&mut self, id: i64) -> bool {
        self.hidden.contains(&id)
    }

    pub fn quoted_of(&mut self, id: i64) -> Option<i64> {
        self.quotes.get(&id).copied()
    }

    pub fn remember_quote(&mut self, id: i64, quoted_id: i64) {
        self.quotes.insert(id, quoted_id);
    }

    pub fn remember_hidden(&mut self, id: i64) {
        self.hidden.insert(id, ());
    }

    pub fn is_quote_muted(&self, quoted_id: i64) -> bool {
        self.config.muted_quotes.contains(&quoted_id)
    }
}

// ---------------------------------------------------------------------- //
// Raw JSON walking
// ---------------------------------------------------------------------- //

/// Walks any JSON value, evaluating every entry-shaped object it finds.
fn walk_any<'a>(w: &mut Walker<'a>, engine: &mut Engine, fx: &mut SideEffects) -> Option<Value<'a>> {
    match w.peek()? {
        b'{' => {
            w.pos += 1;
            walk_object(w, engine, fx)
        }
        b'[' => {
            w.pos += 1;
            let _ = w.array_items(|w| {
                let _ = walk_any(w, engine, fx);
                Some(())
            });
            Some(Value::Array)
        }
        _ => {
            w.skip_value();
            Some(Value::Null)
        }
    }
}

/// One object: an entry or a module item when it has an `entryId`, else a
/// container to descend into.
fn walk_object<'a>(
    w: &mut Walker<'a>,
    engine: &mut Engine,
    fx: &mut SideEffects,
) -> Option<Value<'a>> {
    let mut entry_id: Option<String> = None;
    let mut content_start: Option<usize> = None;
    let mut item_start: Option<usize> = None;
    let _ = w.object_members(|w, key: &JStr| match key.as_bytes() {
        b"entryId" => {
            if let Some(s) = w.member_str() {
                entry_id = Some(s.to_str_lossy());
            }
            Some(Value::Null)
        }
        b"content" => {
            // Consumed after the object closes; the members loop only records
            // where it starts.
            content_start = Some(w.pos);
            w.skip_value();
            Some(Value::Null)
        }
        b"item" => {
            item_start = Some(w.pos);
            w.skip_value();
            Some(Value::Null)
        }
        _ => {
            // Descend into containers; skip scalars whole.
            match w.peek() {
                Some(b'{') => {
                    w.pos += 1;
                    let _ = walk_object(w, engine, fx);
                }
                Some(b'[') => {
                    w.pos += 1;
                    let _ = w.array_items(|w| {
                        let _ = walk_any(w, engine, fx);
                        Some(())
                    });
                }
                _ => {
                    w.skip_value();
                }
            }
            Some(Value::Null)
        }
    });

    let Some(entry_id) = entry_id else { return Some(Value::Object) };
    // A module item: entryId + item(itemContent).
    if let Some(item_start) = item_start {
        let mut iw = Walker::new_at(w.b, item_start);
        let tweet = tweet_from_container(&mut iw);
        evaluate(engine, &entry_id, tweet, fx);
        return Some(Value::Object);
    }
    // A timeline entry: entryId + content. `handle_content` evaluates every
    // entry, including one whose content holds no tweet (a cursor, a user
    // item): the Java path decides those too, so they publish a verdict.
    if let Some(content_start) = content_start {
        let mut cw = Walker::new_at(w.b, content_start);
        let _ = handle_content(&mut cw, engine, &entry_id, fx);
    } else {
        // An entry with no content at all: entry-id rules only.
        evaluate(engine, &entry_id, None, fx);
    }
    Some(Value::Object)
}

/// An entry's `content`: a module (its items, then the entry itself with no
/// tweet of its own), or a single item's content.
fn handle_content<'a>(
    w: &mut Walker<'a>,
    engine: &mut Engine,
    entry_id: &str,
    fx: &mut SideEffects,
) -> Option<Value<'a>> {
    let mut had_items = false;
    let mut had_item_content = false;
    let _ = w.object_members(|w, key: &JStr| match key.as_bytes() {
        b"items" => {
            had_items = true;
            let _ = w.array_items(|w| {
                // A module item: {entryId, item: {itemContent: {tweet_results…}}}.
                let mut item_entry_id: Option<String> = None;
                let mut tweet: Option<TweetView> = None;
                let _ = w.object_members(|w, key: &JStr| match key.as_bytes() {
                    b"entryId" => {
                        if let Some(s) = w.member_str() {
                            item_entry_id = Some(s.to_str_lossy());
                        }
                        Some(Value::Null)
                    }
                    b"item" => {
                        tweet = tweet_from_container(w);
                        Some(Value::Null)
                    }
                    _ => None,
                });
                if let Some(id) = item_entry_id {
                    evaluate(engine, &id, tweet, fx);
                }
                Some(())
            });
            Some(Value::Null)
        }
        b"itemContent" => {
            had_item_content = true;
            let tweet = tweet_from_container(w);
            evaluate(engine, entry_id, tweet, fx);
            Some(Value::Null)
        }
        b"content" => {
            // The legacy timeline's item content is nested one level deeper
            // (content.content.tweetResult).
            had_item_content = true;
            let tweet = tweet_from_container(w);
            evaluate(engine, entry_id, tweet, fx);
            Some(Value::Null)
        }
        _ => None,
    });
    // A module entry itself: decided after its items, with no tweet of its own
    // (what `takeEntryTweet` leaves for it, since the last item took it).
    if had_items {
        evaluate(engine, entry_id, None, fx);
    } else if !had_item_content {
        // A content with neither items nor a tweet (a cursor, a user item):
        // entry-id rules only, like the Java checkEntry sees it.
        evaluate(engine, entry_id, None, fx);
    }
    Some(Value::Object)
}

/// One entry's verdict: the entry-id rules, then the shown post's reasons.
/// Publishes the verdict and queues the same side effects as the Java path.
fn evaluate(engine: &mut Engine, entry_id: &str, tweet: Option<TweetView>, fx: &mut SideEffects) {
    let mut hide = false;
    if engine.entry_id_reason(entry_id, tweet.as_ref(), fx).is_some() {
        hide = true;
    }
    if !hide {
        if let Some(t) = &tweet {
            let (shown, quoted) = Engine::shown_and_quoted(t);
            if let Some(shown) = shown {
                if engine.should_hide(shown, quoted, fx).is_some() {
                    hide = true;
                }
            }
        }
    }
    engine.verdicts.insert(entry_id.to_string(), hide);
}

// ---------------------------------------------------------------------- //
// Extraction
// ---------------------------------------------------------------------- //

/// The tweet of an item-ish object, in every shape X sends:
/// the GraphQL `itemContent.tweet_results`, the legacy `content.tweetResult`,
/// and the one more nesting the legacy timeline puts around both.
fn tweet_from_container(w: &mut Walker) -> Option<TweetView> {
    let mut found = None;
    let _ = w.object_members(|w, key: &JStr| match key.as_bytes() {
        b"tweet_results" | b"tweetResult" => {
            found = tweet_from_results(w);
            Some(Value::Null)
        }
        b"itemContent" | b"content" => {
            if found.is_none() {
                found = tweet_from_container(w);
                if found.is_some() {
                    // Consumed by the recursion.
                }
            } else {
                w.skip_value();
            }
            Some(Value::Null)
        }
        _ => None,
    });
    found
}

/// `tweet_results` / `quoted_status_result` / `retweeted_status_result`:
/// `{"result": <tweet or visibility wrapper>}`.
fn tweet_from_results(w: &mut Walker) -> Option<TweetView> {
    let mut found = None;
    let _ = w.object_members(|w, key: &JStr| match key.as_bytes() {
        b"result" => {
            found = extract_tweet(w);
            Some(Value::Null)
        }
        _ => None,
    });
    found
}

/// A `result` object: a plain tweet, or a `TweetWithVisibilityResults` wrapper
/// whose inner `tweet` X parses through the same JsonApiTweet mapper (so the
/// Java hooks see the inner tweet; the wrapper's own fields are ignored).
fn extract_tweet(w: &mut Walker) -> Option<TweetView> {
    let mut tv = TweetView::default();
    let mut legacy_text: Option<String> = None;
    let mut top_text: Option<String> = None;
    let mut inner: Option<TweetView> = None;
    let _ = w.object_members(|w, key: &JStr| match key.as_bytes() {
        b"rest_id" => {
            tv.id = w.member_i64().filter(|id| *id > 0);
            Some(Value::Null)
        }
        b"content_disclosure" => {
            tv.paid_promotion = disclosure_paid(w);
            Some(Value::Null)
        }
        b"core" => {
            tv.username = username_from_core(w);
            Some(Value::Null)
        }
        b"legacy" => {
            let (text, reply_to_id, reply_to_handle, reposted) = legacy_fields(w);
            legacy_text = text;
            tv.reply_to_id = reply_to_id;
            tv.reply_to_handle = reply_to_handle;
            tv.reposted = reposted.map(Box::new);
            Some(Value::Null)
        }
        b"note_tweet" => {
            tv.text = note_tweet_text(w);
            Some(Value::Null)
        }
        b"quoted_status_result" => {
            tv.quoted = tweet_from_results(w).map(Box::new);
            Some(Value::Null)
        }
        b"retweeted_status_result" => {
            tv.reposted = tweet_from_results(w).map(Box::new);
            Some(Value::Null)
        }
        b"tweet" => {
            // The TweetWithVisibilityResults wrapper's inner tweet.
            inner = extract_tweet(w);
            Some(Value::Null)
        }
        b"full_text" => {
            if let Some(s) = w.member_str() {
                top_text = Some(s.to_str_lossy());
            }
            Some(Value::Null)
        }
        _ => None,
    });
    if let Some(inner) = inner {
        return Some(inner);
    }
    tv.text = tv.text.or(legacy_text).or(top_text);
    Some(tv)
}

/// `content_disclosure.advertising_disclosure.is_paid_promotion`.
fn disclosure_paid(w: &mut Walker) -> Option<bool> {
    let mut paid = None;
    let _ = w.object_members(|w, key: &JStr| match key.as_bytes() {
        b"advertising_disclosure" => {
            let _ = w.object_members(|w, key: &JStr| match key.as_bytes() {
                b"is_paid_promotion" => {
                    paid = w.member_bool();
                    Some(Value::Null)
                }
                _ => None,
            });
            Some(Value::Null)
        }
        _ => None,
    });
    paid
}

/// `core.user_result` (v1.5: the user itself; 12.19.1: a `{"result": user}`
/// union) or `core.user_results.result`. The object is read once and the
/// username comes from its own levels when it has one, else its `result`'s.
fn username_from_core(w: &mut Walker) -> Option<String> {
    let mut username = None;
    let _ = w.object_members(|w, key: &JStr| match key.as_bytes() {
        b"user_result" | b"user_results" => {
            username = username_of_union(w);
            Some(Value::Null)
        }
        _ => None,
    });
    username
}

/// A user union object: the user itself, or `{"result": the user}`.
fn username_of_union(w: &mut Walker) -> Option<String> {
    let mut own: Option<String> = None;
    let mut from_result: Option<String> = None;
    let _ = w.object_members(|w, key: &JStr| match key.as_bytes() {
        b"result" => {
            from_result = username_of_user(w);
            Some(Value::Null)
        }
        b"core" => {
            let _ = w.object_members(|w, key: &JStr| match key.as_bytes() {
                b"screen_name" => {
                    if let Some(s) = w.member_str() {
                        own = Some(s.to_str_lossy());
                    }
                    Some(Value::Null)
                }
                _ => None,
            });
            Some(Value::Null)
        }
        b"legacy" => {
            let _ = w.object_members(|w, key: &JStr| match key.as_bytes() {
                b"screen_name" => {
                    if own.is_none() {
                        if let Some(s) = w.member_str() {
                            own = Some(s.to_str_lossy());
                        }
                    }
                    Some(Value::Null)
                }
                _ => None,
            });
            Some(Value::Null)
        }
        b"screen_name" => {
            if own.is_none() {
                if let Some(s) = w.member_str() {
                    own = Some(s.to_str_lossy());
                }
            }
            Some(Value::Null)
        }
        _ => None,
    });
    own.or(from_result)
}

/// A user object: `core.screen_name` (12.19.1 GraphQL), `legacy.screen_name`,
/// or `screen_name` at the top (the v1.5 API shape).
fn username_of_user(w: &mut Walker) -> Option<String> {
    let mut core_name: Option<String> = None;
    let mut legacy_name: Option<String> = None;
    let mut top_name: Option<String> = None;
    let _ = w.object_members(|w, key: &JStr| match key.as_bytes() {
        b"core" => {
            let _ = w.object_members(|w, key: &JStr| match key.as_bytes() {
                b"screen_name" => {
                    if let Some(s) = w.member_str() {
                        core_name = Some(s.to_str_lossy());
                    }
                    Some(Value::Null)
                }
                _ => None,
            });
            Some(Value::Null)
        }
        b"legacy" => {
            let _ = w.object_members(|w, key: &JStr| match key.as_bytes() {
                b"screen_name" => {
                    if let Some(s) = w.member_str() {
                        legacy_name = Some(s.to_str_lossy());
                    }
                    Some(Value::Null)
                }
                _ => None,
            });
            Some(Value::Null)
        }
        b"screen_name" => {
            if let Some(s) = w.member_str() {
                top_name = Some(s.to_str_lossy());
            }
            Some(Value::Null)
        }
        _ => None,
    });
    core_name.or(legacy_name).or(top_name)
}

/// The legacy object: the reply fields, the full text, and a repost's original.
fn legacy_fields(
    w: &mut Walker,
) -> (Option<String>, Option<i64>, Option<String>, Option<TweetView>) {
    let mut text = None;
    let mut reply_to_id = None;
    let mut reply_to_handle = None;
    let mut reposted = None;
    let _ = w.object_members(|w, key: &JStr| match key.as_bytes() {
        b"full_text" => {
            if let Some(s) = w.member_str() {
                text = Some(s.to_str_lossy());
            }
            Some(Value::Null)
        }
        b"in_reply_to_status_id_str" => {
            if let Some(s) = w.member_str() {
                reply_to_id = s.to_str_lossy().trim().parse::<i64>().ok();
            }
            Some(Value::Null)
        }
        b"in_reply_to_screen_name" => {
            if let Some(s) = w.member_str() {
                reply_to_handle = Some(s.to_str_lossy());
            }
            Some(Value::Null)
        }
        b"retweeted_status_result" => {
            reposted = tweet_from_results(w);
            Some(Value::Null)
        }
        _ => None,
    });
    (text, reply_to_id, reply_to_handle, reposted)
}

/// `note_tweet.note_tweet_results.result.text` (the long-post text).
fn note_tweet_text(w: &mut Walker) -> Option<String> {
    let mut text = None;
    let _ = w.object_members(|w, key: &JStr| match key.as_bytes() {
        b"note_tweet_results" => {
            let _ = w.object_members(|w, key: &JStr| match key.as_bytes() {
                b"result" => {
                    let _ = w.object_members(|w, key: &JStr| match key.as_bytes() {
                        b"text" => {
                            if let Some(s) = w.member_str() {
                                text = Some(s.to_str_lossy());
                            }
                            Some(Value::Null)
                        }
                        _ => None,
                    });
                    Some(Value::Null)
                }
                _ => None,
            });
            Some(Value::Null)
        }
        _ => None,
    });
    text
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::Config;

    fn engine_with(config: Config) -> Engine {
        Engine::new(config, None)
    }

    const HOME: &str = r#"{"data":{"home_timeline_urt":{"instructions":[
      {"type":"TimelineAddEntries","entries":[
        {"entryId":"tweet-100","content":{"entryType":"TimelineTimelineItem","itemContent":{
          "tweet_results":{"result":{"__typename":"Tweet","rest_id":"100",
            "core":{"user_results":{"result":{"core":{"screen_name":"alice"},"legacy":{"name":"Alice"}}}},
            "legacy":{"full_text":"hello world"}}}}}},
        {"entryId":"tweet-200-promoted","content":{"itemContent":{
          "promotedMetadata":{},"tweet_results":{"result":{"rest_id":"200",
            "core":{"user_results":{"result":{"core":{"screen_name":"brand"}}}},
            "legacy":{"full_text":"buy things"}}}}}},
        {"entryId":"tweet-300","content":{"itemContent":{"tweet_results":{"result":{"rest_id":"300",
            "core":{"user_results":{"result":{"legacy":{"screen_name":"bob"}}}},
            "content_disclosure":{"advertising_disclosure":{"is_paid_promotion":true}},
            "legacy":{"full_text":"sponsored by nobody"},
            "note_tweet":{"note_tweet_results":{"result":{"text":"long post\n#ad\nmore"}}}}}}}},
        {"entryId":"tweet-400","content":{"itemContent":{"tweet_results":{"result":{"rest_id":"400",
            "core":{"user_results":{"result":{"core":{"screen_name":"alice"}}}},
            "quoted_status_result":{"result":{"rest_id":"401","core":{"user_results":{"result":{"core":{"screen_name":"brand"}}}},
              "content_disclosure":{"advertising_disclosure":{"is_paid_promotion":true}},"legacy":{"full_text":"an ad quote"}}},
            "legacy":{"full_text":"look at this"}}}}}},
        {"entryId":"tweet-500","content":{"itemContent":{"tweet_results":{"result":{"rest_id":"500",
            "core":{"user_results":{"result":{"core":{"screen_name":"quotee"}}}},
            "legacy":{"in_reply_to_status_id_str":"100","full_text":"hi"}}}}}},
        {"entryId":"who-to-follow-9","content":{"itemContent":{"user_results":{"result":{"core":{"screen_name":"someone"}}}}}},
        {"entryId":"cursor-bottom-0","content":{"entryType":"TimelineTimelineCursor","value":"x"}}
      ]}}]}}"#;

    #[test]
    fn hides_ads_and_logs_promoted() {
        let mut engine = engine_with(Config::initial());
        let fx = engine.pre_parse(HOME.as_bytes());
        let v = |id: &str| *engine.verdicts.get(id).unwrap();
        assert!(!v("tweet-100"));
        assert!(v("tweet-200-promoted")); // promoted entry id
        assert!(v("tweet-300")); // paid partnership + "#ad" line
        assert!(v("tweet-400")); // quotes an ad
        assert!(!v("tweet-500")); // a reply to 100, which was not hidden
        assert!(v("who-to-follow-9"));
        assert!(!v("cursor-bottom-0"));
        assert!(fx.logs.iter().any(|l| l.reason == "Promoted"));
        assert!(fx.logs.iter().any(|l| l.reason == "Paid partnership"));
        assert!(fx.logs.iter().any(|l| l.reason == "Quoted paid partnership"));
        // The quote bookkeeping: 400 quotes 401.
        assert_eq!(engine.quoted_of(400), Some(401));
    }

    #[test]
    fn allow_list_keeps_ads() {
        let mut config = Config::initial();
        config.allow_list.insert("brand".to_string());
        let mut engine = engine_with(config);
        let fx = engine.pre_parse(HOME.as_bytes());
        assert!(!*engine.verdicts.get("tweet-200-promoted").unwrap()); // brand's ad
        assert!(!*engine.verdicts.get("tweet-400").unwrap()); // quotes brand's ad
        // tweet-300's author is bob, not on the list: still hidden.
        assert!(*engine.verdicts.get("tweet-300").unwrap());
        assert!(fx.logs.iter().any(|l| l.reason == "Paid partnership"));
        assert!(!fx.logs.iter().any(|l| l.reason == "Promoted"));
    }

    #[test]
    fn modules_evaluate_items_then_the_module_entry() {
        let body = br##"{"instructions":[{"type":"TimelineAddEntries","entries":[
          {"entryId":"conversationthread-77-3","content":{"entryType":"TimelineTimelineModule","items":[
            {"entryId":"tweet-77-1","item":{"itemContent":{"tweet_results":{"result":{
              "rest_id":"1","core":{"user_results":{"result":{"core":{"screen_name":"a"}}}},
              "legacy":{"full_text":"first"}}}}}},
            {"entryId":"tweet-77-2","item":{"itemContent":{"tweet_results":{"result":{
              "rest_id":"2","core":{"user_results":{"result":{"core":{"screen_name":"b"}}}},
              "content_disclosure":{"advertising_disclosure":{"is_paid_promotion":true}},
              "legacy":{"full_text":"an ad in a thread"}}}}}}
          ]}}]}]}"##;
        let mut engine = engine_with(Config::initial());
        let fx = engine.pre_parse(body);
        assert!(!*engine.verdicts.get("tweet-77-1").unwrap());
        assert!(*engine.verdicts.get("tweet-77-2").unwrap());
        // The module entry itself: entry-id rules only (a 3-part conversation
        // thread with hideAds).
        assert!(*engine.verdicts.get("conversationthread-77-3").unwrap());
        assert!(fx.logs.iter().any(|l| l.reason == "Paid partnership"));
    }

    #[test]
    fn posts_for_you_items_hide_the_module() {
        let body = br##"{"entries":[
          {"entryId":"tweet-88","content":{"items":[
            {"entryId":"tweet-88-tweet-9","item":{"itemContent":{"tweet_results":{"result":{
              "rest_id":"9","core":{"user_results":{"result":{"core":{"screen_name":"x"}}}},
              "legacy":{"full_text":"for you"}}}}}}
          ]}},
          {"entryId":"tweet-89","content":{"itemContent":{"tweet_results":{"result":{
            "rest_id":"10","core":{"user_results":{"result":{"core":{"screen_name":"y"}}}},
            "legacy":{"full_text":"normal"}}}}}}]}"##;
        let mut engine = engine_with(Config::initial());
        engine.pre_parse(body);
        assert!(*engine.verdicts.get("tweet-88-tweet-9").unwrap());
        assert!(*engine.verdicts.get("tweet-88").unwrap()); // the module entry
        assert!(!*engine.verdicts.get("tweet-89").unwrap());
    }

    #[test]
    fn visibility_wrapper_unwraps() {
        let body = br##"{"entries":[{"entryId":"tweet-700","content":{"itemContent":{
          "tweet_results":{"result":{"__typename":"TweetWithVisibilityResults","tweet":{
            "rest_id":"700","core":{"user_results":{"result":{"core":{"screen_name":"brand"}}}},
            "content_disclosure":{"advertising_disclosure":{"is_paid_promotion":true}},
            "legacy":{"full_text":"wrapped ad"}}}}}}}]}"##;
        let mut engine = engine_with(Config::initial());
        let fx = engine.pre_parse(body);
        assert!(*engine.verdicts.get("tweet-700").unwrap());
        assert!(fx.logs.iter().any(|l| l.reason == "Paid partnership"));
    }

    #[test]
    fn replies_to_hidden_posts() {
        let body = br##"{"entries":[
          {"entryId":"tweet-800","content":{"itemContent":{"tweet_results":{"result":{
            "rest_id":"800","core":{"user_results":{"result":{"core":{"screen_name":"bob"}}}},
            "legacy":{"full_text":"#ad"}}}}}},
          {"entryId":"tweet-801","content":{"itemContent":{"tweet_results":{"result":{
            "rest_id":"801","core":{"user_results":{"result":{"core":{"screen_name":"alice"}}}},
            "legacy":{"in_reply_to_status_id_str":"800","full_text":"a reply"}}}}}}]}"##;
        let mut engine = engine_with(Config::initial());
        engine.pre_parse(body);
        assert!(*engine.verdicts.get("tweet-800").unwrap()); // ad label
        assert!(*engine.verdicts.get("tweet-801").unwrap()); // reply to a hidden post
        assert!(engine.is_hidden(800));
    }

    #[test]
    fn country_hides_by_blocked_list_and_queues_lookups() {
        let mut config = Config::initial();
        config.blocked_countries = Countries::parse_list("Yemen");
        let mut engine = Engine::new(config, Some(open_test_db()));
        {
            let db = engine.db.as_mut().unwrap();
            db.put_from_x("yemeni", Some("Yemen"), true);
        }
        let body = br##"{"entries":[
            {"entryId":"tweet-600","content":{"itemContent":{"tweet_results":{"result":{
              "rest_id":"600","core":{"user_results":{"result":{"core":{"screen_name":"yemeni"}}}},
              "legacy":{"full_text":"from sanaa"}}}}}},
            {"entryId":"tweet-601","content":{"itemContent":{"tweet_results":{"result":{
              "rest_id":"601","core":{"user_results":{"result":{"core":{"screen_name":"other"}}}},
              "legacy":{"full_text":"unknown author"}}}}}}]}"##;
        let fx = engine.pre_parse(body);
        assert!(*engine.verdicts.get("tweet-600").unwrap());
        assert!(!*engine.verdicts.get("tweet-601").unwrap());
        assert!(fx.logs.iter().any(|l| l.reason == "Account based in Yemen"));
        assert!(fx.lookups.contains(&"other".to_string()));
    }

    #[test]
    fn non_timeline_responses_are_cheap_noops() {
        let mut engine = engine_with(Config::initial());
        let fx = engine.pre_parse(br#"{"data":{"user":{"core":{"screen_name":"x"}}}}"#);
        assert!(fx.logs.is_empty() && fx.lookups.is_empty());
        assert!(engine.verdicts.is_empty());
    }

    fn open_test_db() -> crate::country_db::CountryDb {
        let dir = std::env::temp_dir().join(format!("piko-engine-test-{}", std::process::id()));
        let _ = std::fs::create_dir_all(&dir);
        crate::country_db::CountryDb::open(dir.join("c.db").to_str().unwrap()).unwrap()
    }
}

#[cfg(test)]
mod real_response_tests {
    use super::*;
    use crate::config::{parse_allow_list, Config};

    // A real /2/timeline/home.json response from the headless rig (the
    // 2026-11-12 capture), trimmed to one normal post (author @lodzy_), one
    // promoted post and a cursor, and a real search module.
    const HOME: &[u8] = include_bytes!("../tests/legacy-home.json");
    const MODULE: &[u8] = include_bytes!("../tests/legacy-module.json");
    const HANDLE: &str = "lodzy_";

    #[test]
    fn real_legacy_home_extracts_the_author() {
        // The username extraction is the load-bearing part: the legacy
        // timeline nests content.content.tweetResult and wraps the user in
        // core.user_result.result. The allow list proves it read the handle.
        let mut config = Config::initial();
        config.allow_list = parse_allow_list(HANDLE);
        let mut engine = Engine::new(config, None);
        engine.pre_parse(HOME);

        // Find the normal tweet's entry id.
        let entries = entry_ids(HOME);
        let normal = entries.iter().find(|id| id.starts_with("tweet-")).unwrap().clone();
        let promoted = entries.iter().find(|id| id.contains("promoted")).unwrap().clone();

        // hideAds is on and the promoted entry id says "promoted": hidden
        // unless the author is allowed — @lodzy_ is, the promoted one is not.
        assert!(!*engine.verdicts.get(&normal).unwrap());
        assert!(*engine.verdicts.get(&promoted).unwrap());
        // Without the allow list the promoted entry would hide either way; the
        // normal one must stay visible regardless.
        let mut engine2 = Engine::new(Config::initial(), None);
        engine2.pre_parse(HOME);
        assert!(!*engine2.verdicts.get(&normal).unwrap());
        assert!(*engine2.verdicts.get(&promoted).unwrap());
        // The cursor entry gets a verdict too (keep).
        let cursor = entries.iter().find(|id| id.starts_with("cursor")).unwrap();
        assert!(!*engine2.verdicts.get(cursor).unwrap());
    }

    #[test]
    fn real_legacy_module_items_are_evaluated() {
        let mut engine = Engine::new(Config::initial(), None);
        engine.pre_parse(MODULE);
        // The module entry and every item got a verdict.
        let entries = entry_ids(MODULE);
        assert!(entries.iter().any(|id| id.contains("conversation")));
        assert!(entries.len() >= 3);
        for id in &entries {
            assert!(engine.verdicts.contains_key(id), "no verdict for {id}");
        }
    }

    /// Every "entryId" string value in a response, in order.
    fn entry_ids(body: &[u8]) -> Vec<String> {
        use crate::scanner::{JStr, Value, Walker};
        let mut ids = Vec::new();
        let mut w = Walker::new(body);
        collect(&mut w, &mut ids);
        ids
    }

    fn collect<'a>(w: &mut Walker<'a>, ids: &mut Vec<String>) -> Option<()> {
        match w.peek()? {
            b'{' => {
                w.pos += 1;
                w.object_members(|w, key| {
                    if key.as_bytes() == b"entryId" {
                        if let Some(s) = w.member_str() {
                            ids.push(s.to_str_lossy());
                        }
                        Some(Value::Null)
                    } else {
                        // Descend into containers, skip scalars.
                        match w.peek() {
                            Some(b'{') | Some(b'[') => {
                                collect(w, ids);
                            }
                            _ => {
                                w.skip_value();
                            }
                        }
                        Some(Value::Null)
                    }
                });
                Some(())
            }
            b'[' => {
                w.pos += 1;
                w.array_items(|w| {
                    collect(w, ids);
                    Some(())
                });
                Some(())
            }
            _ => {
                w.skip_value();
                Some(())
            }
        }
    }
}
