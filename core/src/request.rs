//! What a request says about the screen it is for (iOS: the rewrite runs per
//! request, so the request itself names its screen more precisely than the
//! top screen would). Android reports the screen from its activities instead;
//! both feed the same `Screen` to the same rules.

use serde_json::Value;

use crate::engine::{norm_handle, Screen};

/// The screen and the open post (a conversation's focal post, never hidden by
/// muting) a GraphQL operation is for. `None` for the screen = not a request
/// that names one (the current screen applies).
pub fn context(operation: &str, variables: Option<&str>) -> (Option<Screen>, Option<i64>) {
    let vars: Option<Value> = variables.and_then(|v| serde_json::from_str(v).ok());
    let vars = vars.as_ref().and_then(|v| v.as_object());
    let id_of = |keys: &[&str]| -> Option<i64> {
        let m = vars?;
        keys.iter().find_map(|k| match m.get(*k)? {
            Value::String(s) => s.parse::<i64>().ok(),
            Value::Number(n) => n.as_i64(),
            _ => None,
        })
        .filter(|id| *id > 0)
    };
    let str_of = |keys: &[&str]| -> Option<String> {
        let m = vars?;
        keys.iter().find_map(|k| m.get(*k)?.as_str().and_then(norm_handle))
    };
    if operation.starts_with("Bookmark") && operation.ends_with("Timeline") {
        return (Some(Screen::Bookmarks), None);
    }
    if operation == "ConversationTimeline" || operation == "TweetDetail" || operation == "TweetDetailTimeline" {
        let focal = id_of(&["focalTweetId", "focal_tweet_id", "tweetId", "tweet_id", "rest_id", "id"]);
        return (Some(Screen::Other), focal);
    }
    let profile = (operation.starts_with("Profile") && operation.ends_with("Timeline"))
        || operation == "UserProfileHighlightsTimeline"
        || operation.starts_with("UserTweets")
        || operation == "UserMedia"
        || operation == "UserHighlightsTweets"
        || operation == "Likes";
    if profile {
        let id = id_of(&["userId", "user_id", "rest_id", "userRestId", "id"]);
        let handle = str_of(&["screen_name", "screenName", "screenname"]);
        if id.is_some() || handle.is_some() {
            return (Some(Screen::Profile { handle, id }), None);
        }
    }
    (None, None)
}

/// "…/graphql/<queryId>/<Operation>?…" → "Operation".
pub fn operation_of(path: &str) -> Option<&str> {
    let path = path.split('?').next()?;
    let at = path.find("/graphql/")?;
    // "<queryId>/<Operation>"
    let mut parts = path[at + 9..].split('/').filter(|p| !p.is_empty());
    let (_query_id, op) = (parts.next()?, parts.next()?);
    Some(op)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn operations() {
        assert_eq!(operation_of("https://api.x.com/graphql/abc123/HomeTimeline?variables=%7B%7D"), Some("HomeTimeline"));
        assert_eq!(operation_of("/i/api/graphql/abc/ConversationTimeline"), Some("ConversationTimeline"));
        assert_eq!(operation_of("https://api.x.com/1.1/statuses/show.json"), None);
    }

    #[test]
    fn contexts() {
        assert!(matches!(context("BookmarkTimeline", None), (Some(Screen::Bookmarks), None)));
        assert!(matches!(context("BookmarkFolderTimeline", Some(r#"{"bookmark_collection_id":"5"}"#)).0, Some(Screen::Bookmarks)));
        let (s, focal) = context("ConversationTimeline", Some(r#"{"focalTweetId":"1234","with_rux_injections":false}"#));
        assert!(matches!(s, Some(Screen::Other)));
        assert_eq!(focal, Some(1234));
        match context("ProfileTimeline", Some(r#"{"userId":"42","count":20}"#)).0 {
            Some(Screen::Profile { id, .. }) => assert_eq!(id, Some(42)),
            _ => panic!("profile"),
        }
        match context("UserTweets", Some(r#"{"screen_name":"@Someone"}"#)).0 {
            Some(Screen::Profile { handle, .. }) => assert_eq!(handle.as_deref(), Some("someone")),
            _ => panic!("profile by handle"),
        }
        // A profile timeline that names nobody, and other timelines: the current screen applies.
        assert!(context("ProfileTimeline", Some("{}")).0.is_none());
        assert!(context("HomeTimeline", Some(r#"{"count":20}"#)).0.is_none());
        assert!(context("HomeTimeline", Some("not json")).0.is_none());
    }
}
