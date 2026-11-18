//! The local "account based in" database: lowercased handle → country, where
//! it came from and when the shared cache and X were last asked. Same file and
//! schema as the Java original's `piko_countries.db`, and the same memory
//! caches and retry windows, so a database written by either side reads the
//! same. The Java `CountryStore` becomes a thin JNI facade over this.

use rusqlite::{params, Connection, OptionalExtension};
use std::sync::Mutex;

use crate::lru::LruMap;

pub const CLOUD_RETRY_MS: i64 = 3 * 86_400_000;
pub const X_RETRY_MS: i64 = 30 * 86_400_000;
const MEMORY_CAP: usize = 5_000;
const MISS_CAP: usize = 4_000;

/// One account. `country` is `None` while unknown.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Record {
    pub country: Option<String>,
    pub source: Option<String>, // "x" (X said so), "cloud" (shared cache)
    pub accurate: bool,
    pub cloud_asked_at: i64,
    pub x_asked_at: i64,
    pub x_answered_at: i64,
    pub contributed_at: i64,
    pub contributed_country: Option<String>,
}

/// `CountryStore.normalize`: trim, lowercase, strip `@`, and require 1–20
/// letters/digits/underscores. Returns `None` for anything else.
pub fn normalize(handle: &str) -> Option<String> {
    let h = handle.trim().to_lowercase();
    let h = h.strip_prefix('@').unwrap_or(&h);
    let n = h.len();
    if n == 0 || n > 20 {
        return None;
    }
    if !h.chars().all(|c| c.is_ascii_alphanumeric() || c == '_') {
        return None;
    }
    Some(h.to_string())
}

pub struct CountryDb {
    conn: Mutex<Connection>,
    memory: LruMap<String, Record>,
    misses: LruMap<String, ()>,
}

impl CountryDb {
    /// Opens (creating if needed) the same database file the Java helper used.
    pub fn open(path: &str) -> rusqlite::Result<CountryDb> {
        let conn = Connection::open(path)?;
        conn.pragma_update(None, "journal_mode", "DELETE")?;
        conn.execute(
            "CREATE TABLE IF NOT EXISTS countries (h TEXT PRIMARY KEY, co TEXT, src TEXT, \
             acc INTEGER, cq INTEGER, xq INTEGER, xa INTEGER, ct INTEGER, cco TEXT)",
            [],
        )?;
        Ok(CountryDb {
            conn: Mutex::new(conn),
            memory: LruMap::new(MEMORY_CAP),
            misses: LruMap::new(MISS_CAP),
        })
    }

    fn select_record(conn: &Connection, h: &str) -> Option<Record> {
        conn.query_row(
            "SELECT co, src, acc, cq, xq, xa, ct, cco FROM countries WHERE h = ?1",
            params![h],
            |row| {
                Ok(Record {
                    country: row.get(0)?,
                    source: row.get(1)?,
                    accurate: row.get::<_, i64>(2)? != 0,
                    cloud_asked_at: row.get(3)?,
                    x_asked_at: row.get(4)?,
                    x_answered_at: row.get(5)?,
                    contributed_at: row.get(6)?,
                    contributed_country: row.get(7)?,
                })
            },
        )
        .optional()
        .ok()
        .flatten()
    }

    fn save(conn: &Connection, h: &str, rec: &Record) {
        let _ = conn.execute(
            "INSERT OR REPLACE INTO countries (h, co, src, acc, cq, xq, xa, ct, cco) \
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            params![
                h,
                rec.country,
                rec.source,
                rec.accurate as i64,
                rec.cloud_asked_at,
                rec.x_asked_at,
                rec.x_answered_at,
                rec.contributed_at,
                rec.contributed_country
            ],
        );
    }

    fn edit(&mut self, h: &str) -> Record {
        if let Some(rec) = self.memory.get(&h.to_string()) {
            return rec.clone();
        }
        if let Some(rec) = Self::select_record(&self.conn.lock().unwrap(), h) {
            self.misses.remove(&h.to_string());
            self.memory.insert(h.to_string(), rec.clone());
            return rec;
        }
        let rec = Record {
            accurate: true,
            ..Default::default()
        };
        self.misses.remove(&h.to_string());
        self.memory.insert(h.to_string(), rec.clone());
        rec
    }

    /// The record for a handle (memory, then the database), or `None` if it was
    /// never seen. Mirrors `CountryStore.get`.
    pub fn get(&mut self, handle: &str) -> Option<Record> {
        let h = normalize(handle)?;
        if let Some(rec) = self.memory.get(&h) {
            return Some(rec.clone());
        }
        if self.misses.contains(&h) {
            return None;
        }
        let rec = Self::select_record(&self.conn.lock().unwrap(), &h);
        match rec {
            Some(r) => {
                self.memory.insert(h.clone(), r.clone());
                Some(r)
            }
            None => {
                self.misses.insert(h, ());
                None
            }
        }
    }

    /// The known country of a handle, or `None`. Never touches the network.
    pub fn country(&mut self, handle: &str) -> Option<String> {
        self.get(handle).and_then(|r| r.country)
    }

    /// Puts a handle's record into the memory cache (used by bulk pushes).
    pub fn put_memory(&mut self, handle: &str, rec: Record) {
        if let Some(h) = normalize(handle) {
            self.misses.remove(&h);
            self.memory.insert(h, rec);
        }
    }

    /// X's own answer. Returns whether the known country changed, mirroring
    /// `CountryStore.putFromX`.
    pub fn put_from_x(&mut self, handle: &str, country: Option<&str>, accurate: bool) -> bool {
        let Some(h) = normalize(handle) else { return false };
        let mut rec = self.edit(&h);
        let now = now_ms();
        rec.x_asked_at = now;
        let mut changed = false;
        if let Some(country) = country {
            if !country.is_empty() {
                changed = rec.country.as_deref() != Some(country);
                rec.country = Some(country.to_string());
                rec.source = Some("x".to_string());
                rec.accurate = accurate;
                rec.x_answered_at = now;
            }
        }
        Self::save(&self.conn.lock().unwrap(), &h, &rec);
        self.memory.insert(h, rec);
        changed
    }

    /// The shared cache's answer; a known country is never replaced by an
    /// unknown one and X's own answer is never overwritten. Mirrors
    /// `CountryStore.putFromCloud`.
    pub fn put_from_cloud(&mut self, handle: &str, country: Option<&str>, accurate: bool) -> bool {
        let Some(h) = normalize(handle) else { return false };
        let mut rec = self.edit(&h);
        rec.cloud_asked_at = now_ms();
        let mut changed = false;
        if let Some(country) = country {
            if !country.is_empty() && rec.source.as_deref() != Some("x") {
                changed = rec.country.as_deref() != Some(country);
                rec.country = Some(country.to_string());
                rec.source = Some("cloud".to_string());
                rec.accurate = accurate;
            }
        }
        Self::save(&self.conn.lock().unwrap(), &h, &rec);
        self.memory.insert(h, rec);
        changed
    }

    pub fn mark_contributed(&mut self, handle: &str, country: &str) {
        let Some(h) = normalize(handle) else { return };
        let mut rec = self.edit(&h);
        rec.contributed_at = now_ms();
        rec.contributed_country = Some(country.to_string());
        Self::save(&self.conn.lock().unwrap(), &h, &rec);
        self.memory.insert(h, rec);
    }

    pub fn mark_x_asked(&mut self, handle: &str) {
        let Some(h) = normalize(handle) else { return };
        let mut rec = self.edit(&h);
        rec.x_asked_at = now_ms();
        Self::save(&self.conn.lock().unwrap(), &h, &rec);
        self.memory.insert(h, rec);
    }

    /// Whether the shared cache should be asked about a handle now.
    pub fn needs_cloud(&mut self, handle: &str, now: i64) -> bool {
        match self.get(handle) {
            None => true,
            Some(rec) => rec.country.is_none() && now - rec.cloud_asked_at >= CLOUD_RETRY_MS,
        }
    }

    /// Whether X should be asked about a handle now.
    pub fn needs_x(&mut self, handle: &str, now: i64) -> bool {
        match self.get(handle) {
            Some(rec) => {
                rec.country.is_none() && rec.cloud_asked_at > 0 && now - rec.x_asked_at >= X_RETRY_MS
            }
            None => false,
        }
    }

    pub fn count(&self) -> i32 {
        self.conn.lock().unwrap()
            .query_row("SELECT COUNT(*) FROM countries WHERE co IS NOT NULL", [], |r| r.get(0))
            .unwrap_or(0)
    }

    pub fn clear(&mut self) {
        self.memory.clear();
        self.misses.clear();
        let _ = self.conn.lock().unwrap().execute("DELETE FROM countries", []);
    }

    /// All handles with a known country, for the initial memory warm-up.
    pub fn all_known(&self) -> Vec<(String, String)> {
        let conn = self.conn.lock().unwrap();
        let Ok(mut stmt) = conn.prepare("SELECT h, co FROM countries WHERE co IS NOT NULL")
        else {
            return Vec::new();
        };
        let rows = stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)));
        match rows {
            Ok(iter) => iter.filter_map(Result::ok).collect(),
            Err(_) => Vec::new(),
        }
    }
}

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tmpdb() -> CountryDb {
        let dir = std::env::temp_dir().join(format!("piko-core-test-{}", std::process::id()));
        let _ = std::fs::create_dir_all(&dir);
        CountryDb::open(dir.join("c.db").to_str().unwrap()).unwrap()
    }

    #[test]
    fn normalizes_handles() {
        assert_eq!(normalize("  @Alice_01 "), Some("alice_01".to_string()));
        assert_eq!(normalize("no-hyphens"), None);
        assert_eq!(normalize(""), None);
        assert_eq!(normalize(&"x".repeat(21)), None);
    }

    #[test]
    fn x_and_cloud_sources() {
        let mut db = tmpdb();
        assert!(db.put_from_x("alice", Some("Saudi Arabia"), true));
        assert_eq!(db.country("alice").as_deref(), Some("Saudi Arabia"));
        // Cloud does not overwrite X's answer.
        assert!(!db.put_from_cloud("alice", Some("France"), false));
        assert_eq!(db.country("alice").as_deref(), Some("Saudi Arabia"));
        // Cloud fills an unknown handle.
        assert!(db.put_from_cloud("bob", Some("France"), false));
        assert_eq!(db.country("bob").as_deref(), Some("France"));
        assert!(!db.needs_cloud("bob", now_ms()));
    }

    #[test]
    fn misses_are_remembered() {
        let mut db = tmpdb();
        assert!(db.get("carol").is_none());
        assert!(db.get("carol").is_none()); // from the misses cache
        db.put_from_x("carol", None, true);
        assert!(db.get("carol").is_some()); // x asked, still unknown country
    }

    #[test]
    fn persists_across_reopen() {
        let dir = std::env::temp_dir().join(format!("piko-core-test2-{}", std::process::id()));
        let _ = std::fs::create_dir_all(&dir);
        let path = dir.join("c.db");
        {
            let mut db = CountryDb::open(path.to_str().unwrap()).unwrap();
            db.put_from_x("dave", Some("Yemen"), true);
        }
        let mut db = CountryDb::open(path.to_str().unwrap()).unwrap();
        assert_eq!(db.country("dave").as_deref(), Some("Yemen"));
    }
}
