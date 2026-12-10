//! Android's AdvancedSearch.query: the search X's web "Advanced search" form writes, from the
//! form's fields, so both apps build the same query. The fields come as JSON:
//! `{"all", "exact", "any", "none", "hashtags", "from", "to", "mentioning", "minReplies",
//! "minLikes", "minReposts", "lang", "since", "until"}` (text) and `"replies"`, `"links"`
//! (0 include, 1 exclude, 2 only).

use serde_json::Value;

fn text<'a>(f: &'a Value, key: &str) -> &'a str {
    f.get(key).and_then(Value::as_str).unwrap_or("").trim()
}

fn words<'a>(f: &'a Value, key: &str) -> impl Iterator<Item = &'a str> {
    text(f, key).split(|c: char| c.is_whitespace() || c == ',').filter(|w| !w.is_empty())
}

fn handle(w: &str) -> &str {
    w.strip_prefix('@').unwrap_or(w)
}

fn push(q: &mut String, s: &str) {
    if !q.is_empty() {
        q.push(' ');
    }
    q.push_str(s);
}

/// "(a OR b)" for several, "a" for one.
fn any_of(q: &mut String, terms: Vec<String>) {
    match terms.len() {
        0 => {}
        1 => push(q, &terms[0]),
        _ => push(q, &format!("({})", terms.join(" OR "))),
    }
}

pub fn query(fields: &str) -> String {
    let f: Value = serde_json::from_str(fields).unwrap_or(Value::Null);
    let mut q = String::new();
    for w in words(&f, "all") {
        push(&mut q, w);
    }
    let exact = text(&f, "exact").replace('"', "");
    if !exact.is_empty() {
        push(&mut q, &format!("\"{exact}\""));
    }
    any_of(&mut q, words(&f, "any").map(String::from).collect());
    for w in words(&f, "none") {
        push(&mut q, &format!("-{w}"));
    }
    any_of(&mut q, words(&f, "hashtags").map(|w| if w.starts_with('#') { w.to_string() } else { format!("#{w}") }).collect());
    any_of(&mut q, words(&f, "from").map(|w| format!("from:{}", handle(w))).collect());
    any_of(&mut q, words(&f, "to").map(|w| format!("to:{}", handle(w))).collect());
    any_of(&mut q, words(&f, "mentioning").map(|w| format!("@{}", handle(w))).collect());
    for (key, op) in [("replies", "filter:replies"), ("links", "filter:links")] {
        match f.get(key).and_then(Value::as_i64) {
            Some(2) => push(&mut q, op),
            Some(1) => push(&mut q, &format!("-{op}")),
            _ => {}
        }
    }
    for (key, op) in [("minReplies", "min_replies:"), ("minLikes", "min_faves:"), ("minReposts", "min_retweets:")] {
        let n = text(&f, key);
        if !n.is_empty() {
            push(&mut q, &format!("{op}{n}"));
        }
    }
    for (key, op) in [("lang", "lang:"), ("until", "until:"), ("since", "since:")] {
        let v = text(&f, key);
        if !v.is_empty() {
            push(&mut q, &format!("{op}{v}"));
        }
    }
    q.trim().to_string()
}

#[cfg(test)]
mod tests {
    use super::query;

    #[test]
    fn same_query_as_the_web_form() {
        let q = query(
            r#"{"all":"what's happening","exact":"happy \"hour\"","any":"cats, dogs","none":"rain",
                "hashtags":"tbt #fun","from":"@a b","to":"c","mentioning":"@d","replies":1,"links":2,
                "minReplies":"3","minLikes":"","minReposts":"5","lang":"ar","since":"2026-01-01","until":"2026-02-01"}"#,
        );
        assert_eq!(
            q,
            "what's happening \"happy hour\" (cats OR dogs) -rain (#tbt OR #fun) (from:a OR from:b) to:c @d \
             -filter:replies filter:links min_replies:3 min_retweets:5 lang:ar until:2026-02-01 since:2026-01-01"
        );
        assert_eq!(query(r#"{"all":"  ","replies":0}"#), "");
        assert_eq!(query("not json"), "");
    }
}
