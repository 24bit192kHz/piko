//! Piko's muted words, matched exactly as `MutedWords` (Java) matches them:
//! the same normalization (lower case; Arabic without diacritics and tatweel,
//! with one alef; no direction marks or joiners; runs of spaces as one) and the
//! same edges (Latin-like words match whole words only; Arabic ones also inside
//! a word, since Arabic writes "and", "the", "to" as prefixes).

use std::collections::HashSet;

#[derive(Debug, Clone, Default)]
pub struct MutedWords {
    /// (normalized word, needs a boundary before, needs a boundary after)
    words: Vec<(String, bool, bool)>,
    raw: String,
}

impl MutedWords {
    /// The setting's raw value: words separated by commas, Arabic commas or new lines.
    pub fn parse(raw: &str) -> MutedWords {
        let mut seen = HashSet::new();
        let mut words = Vec::new();
        for w in raw.split([',', '،', '\n']) {
            let n = norm(w);
            if n.is_empty() || !seen.insert(n.clone()) {
                continue;
            }
            let first = n.chars().next().unwrap();
            let last = n.chars().next_back().unwrap();
            words.push((n, needs_boundary(first), needs_boundary(last)));
        }
        MutedWords { words, raw: raw.to_string() }
    }

    pub fn raw(&self) -> &str {
        &self.raw
    }

    pub fn is_empty(&self) -> bool {
        self.words.is_empty()
    }

    /// The muted word the text contains, or `None`.
    pub fn match_in(&self, text: &str) -> Option<&str> {
        if self.words.is_empty() || text.is_empty() {
            return None;
        }
        let t = norm(text);
        for (w, before, after) in &self.words {
            let mut from = 0;
            while let Some(rel) = t[from..].find(w.as_str()) {
                let at = from + rel;
                let end = at + w.len();
                let blocked_before = *before && t[..at].chars().next_back().is_some_and(is_letter_or_digit);
                let blocked_after = *after && t[end..].chars().next().is_some_and(is_letter_or_digit);
                if !blocked_before && !blocked_after {
                    return Some(w);
                }
                // Java's indexOf(w, at + 1): the next start one character on.
                from = at + t[at..].chars().next().map_or(1, char::len_utf8);
            }
        }
        None
    }
}

/// `Character.isLetterOrDigit` (close enough: Unicode alphabetic or numeric).
pub fn is_letter_or_digit(c: char) -> bool {
    c.is_alphanumeric()
}

fn is_arabic_script(c: char) -> bool {
    matches!(c as u32,
        0x0600..=0x06FF | 0x0750..=0x077F | 0x0870..=0x089F | 0x08A0..=0x08FF
        | 0xFB50..=0xFDFF | 0xFE70..=0xFEFF | 0x10E60..=0x10E7F | 0x1EC70..=0x1ECBF
        | 0x1ED00..=0x1ED4F | 0x1EE00..=0x1EEFF)
}

fn needs_boundary(c: char) -> bool {
    is_letter_or_digit(c) && !is_arabic_script(c)
}

/// `Character.isWhitespace`: Unicode spaces except the no-break ones, plus the ASCII separators.
fn is_java_whitespace(c: char) -> bool {
    match c {
        '\u{00A0}' | '\u{2007}' | '\u{202F}' => false,
        '\u{1C}'..='\u{1F}' => true,
        _ => c.is_whitespace(),
    }
}

/// `Character.toLowerCase(char)`: one UTF-16 unit in, one out (astral characters stay).
fn java_lower(c: char) -> char {
    if (c as u32) > 0xFFFF {
        return c;
    }
    let mut l = c.to_lowercase();
    match (l.next(), l.next()) {
        (Some(one), None) => one,
        // A multi-character lower case (İ → i̇): Java's single-char mapping keeps the base letter.
        (Some(first), Some(_)) if c == '\u{0130}' => first,
        _ => c,
    }
}

/// Lower case; Arabic without diacritics and tatweel, with one alef; no direction
/// marks or joiners; runs of spaces as one, none at the ends.
pub fn norm(s: &str) -> String {
    let mut b = String::with_capacity(s.len());
    let mut space = false;
    for mut c in s.chars() {
        let u = c as u32;
        if (0x064B..=0x065F).contains(&u)
            || u == 0x0670
            || u == 0x0640
            || (0x200B..=0x200F).contains(&u)
            || u == 0x061C
            || (0x2066..=0x2069).contains(&u)
            || (0x202A..=0x202E).contains(&u)
            || u == 0xFEFF
        {
            continue;
        }
        if matches!(c, 'أ' | 'إ' | 'آ' | 'ٱ') {
            c = 'ا';
        }
        if is_java_whitespace(c) {
            if !b.is_empty() {
                space = true;
            }
            continue;
        }
        if space {
            b.push(' ');
            space = false;
        }
        b.push(java_lower(c));
    }
    b
}


/// Android's `MutedWords.clean`: a selection as a muted word, on one line without list separators,
/// without punctuation around it, at most 100 characters.
pub fn clean_selection(s: &str) -> String {
    let mut t = String::with_capacity(s.len());
    let mut gap = false;
    for c in s.chars() {
        if c == ',' || c == '،' || c.is_whitespace() {
            gap = true;
            continue;
        }
        if gap && !t.is_empty() {
            t.push(' ');
        }
        gap = false;
        t.push(c);
    }
    let t = t.trim_start_matches(|c| !keep(c)).trim_end_matches(|c| !keep(c));
    if t.chars().count() > 100 {
        t.chars().take(100).collect::<String>().trim().to_string()
    } else {
        t.to_string()
    }
}

/// What `clean` keeps at a word's ends: letters, digits, '#', '@', '$', and symbols such as emoji
/// (Java's OTHER_SYMBOL, here by the blocks that hold them).
fn keep(c: char) -> bool {
    let u = c as u32;
    is_letter_or_digit(c)
        || matches!(c, '#' | '@' | '$')
        || (0x2190..=0x2BFF).contains(&u)
        || (0x1F000..=0x1FAFF).contains(&u)
        || u == 0x00A9
        || u == 0x00AE
}

/// The words of the setting's value, in order (Android's `wordList`).
fn word_list(raw: &str) -> Vec<&str> {
    raw.split([',', '،', '\n']).map(str::trim).filter(|w| !w.is_empty()).collect()
}

/// The setting's value with `word` added (", "-joined as Android writes it), or `None` when an equal
/// word (after `norm`) is there already.
pub fn add_word(raw: &str, word: &str) -> Option<String> {
    let n = norm(word);
    let mut list = word_list(raw);
    if n.is_empty() || list.iter().any(|w| norm(w) == n) {
        return None;
    }
    list.push(word.trim());
    Some(list.join(", "))
}

/// The setting's value without `word` (Undo).
pub fn remove_word(raw: &str, word: &str) -> String {
    let n = norm(word);
    word_list(raw).into_iter().filter(|w| norm(w) != n).collect::<Vec<_>>().join(", ")
}

#[cfg(test)]
mod tests {
    #[test]
    fn selection_becomes_a_word() {
        use super::{add_word, clean_selection, remove_word};
        assert_eq!(clean_selection("  “too,\nhii!” "), "too hii");
        assert_eq!(clean_selection("(#moots)"), "#moots");
        assert_eq!(clean_selection("...😀!"), "😀");
        assert_eq!(clean_selection("?!"), "");
        assert_eq!(add_word("a, b", "Too").as_deref(), Some("a, b, Too"));
        assert_eq!(add_word("a, too", "TOO"), None);
        assert_eq!(add_word("", "x").as_deref(), Some("x"));
        assert_eq!(remove_word("a, Too، b", "too"), "a, b");
    }

    use super::*;

    #[test]
    fn latin_whole_words_arabic_inside_words() {
        let m = MutedWords::parse("cat, الحوثي ،  Spoiler Alert");
        assert_eq!(m.match_in("a CAT sat"), Some("cat"));
        assert_eq!(m.match_in("concatenate"), None);
        assert_eq!(m.match_in("cat."), Some("cat"));
        assert_eq!(m.match_in("وبالحوثي اليوم"), Some("الحوثي"));
        assert_eq!(m.match_in("SPOILER   alert!"), Some("spoiler alert"));
    }

    #[test]
    fn arabic_normalization() {
        // Diacritics, tatweel and alef forms.
        let m = MutedWords::parse("أحمد");
        assert_eq!(m.match_in("قال احمـــد"), Some("احمد"));
        assert_eq!(m.match_in("قال أَحْمَد"), Some("احمد"));
        // Direction marks inside the word.
        assert_eq!(m.match_in("ا\u{200F}حمد"), Some("احمد"));
    }

    #[test]
    fn second_occurrence_counts() {
        let m = MutedWords::parse("cat");
        assert_eq!(m.match_in("cats and a cat"), Some("cat"));
    }

    #[test]
    fn empty_and_duplicates() {
        let m = MutedWords::parse(" , ,\n");
        assert!(m.is_empty());
        let m = MutedWords::parse("a,A, a ");
        assert_eq!(m.words.len(), 1);
    }
}
