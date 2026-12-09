//! An access-ordered LRU map, mirroring the Java original's
//! `LinkedHashMap(accessOrder=true)` with `removeEldestEntry` caps.

use std::collections::HashMap;
use std::hash::Hash;

/// Entries live in a slab; `links` chains them from `head` (eldest) to
/// `tail` (newest). `get` and `insert` move the entry to the tail.
pub struct LruMap<K, V> {
    cap: usize,
    entries: HashMap<K, usize>,
    keys: Vec<Option<K>>,
    values: Vec<Option<V>>,
    prev: Vec<usize>,
    next: Vec<usize>,
    head: usize, // eldest
    tail: usize, // newest
    in_use: usize,
}

const NIL: usize = usize::MAX;

impl<K: Eq + Hash + Clone, V> LruMap<K, V> {
    pub fn new(cap: usize) -> Self {
        LruMap {
            cap,
            entries: HashMap::new(),
            keys: Vec::new(),
            values: Vec::new(),
            prev: Vec::new(),
            next: Vec::new(),
            head: NIL,
            tail: NIL,
            in_use: 0,
        }
    }

    fn unlink(&mut self, i: usize) {
        let (p, n) = (self.prev[i], self.next[i]);
        if p != NIL {
            self.next[p] = n;
        } else {
            self.head = n;
        }
        if n != NIL {
            self.prev[n] = p;
        } else {
            self.tail = p;
        }
        self.prev[i] = NIL;
        self.next[i] = NIL;
    }

    fn link_tail(&mut self, i: usize) {
        if self.head == NIL {
            self.head = i;
            self.tail = i;
            return;
        }
        self.prev[i] = self.tail;
        self.next[i] = NIL;
        self.next[self.tail] = i;
        self.tail = i;
    }

    /// Reads a value and refreshes its age. `None` when absent (no insertion).
    pub fn get(&mut self, k: &K) -> Option<&V> {
        let i = *self.entries.get(k)?;
        self.unlink(i);
        self.link_tail(i);
        self.values[i].as_ref()
    }

    /// Reads a value without refreshing its age.
    pub fn peek(&self, k: &K) -> Option<&V> {
        let i = *self.entries.get(k)?;
        self.values[i].as_ref()
    }

    pub fn contains(&mut self, k: &K) -> bool {
        self.entries.contains_key(k)
    }

    /// Inserts or refreshes, evicting the eldest entries past the cap.
    pub fn insert(&mut self, k: K, v: V) {
        if let Some(&i) = self.entries.get(&k) {
            self.values[i] = Some(v);
            self.unlink(i);
            self.link_tail(i);
            return;
        }
        // A free slot, or grow.
        let i = if self.in_use < self.keys.len() {
            let mut found = self.keys.len();
            for slot in 0..self.keys.len() {
                if self.keys[slot].is_none() {
                    found = slot;
                    break;
                }
            }
            if found == self.keys.len() {
                self.grow();
                self.keys.len() - 1
            } else {
                found
            }
        } else {
            self.grow();
            self.keys.len() - 1
        };
        self.keys[i] = Some(k.clone());
        self.values[i] = Some(v);
        self.prev[i] = NIL;
        self.next[i] = NIL;
        self.entries.insert(k, i);
        self.link_tail(i);
        self.in_use += 1;
        while self.entries.len() > self.cap {
            if self.head == NIL {
                break;
            }
            let eldest = self.head;
            if let Some(ek) = self.keys[eldest].take() {
                self.entries.remove(&ek);
            }
            self.values[eldest] = None;
            self.unlink(eldest);
            self.in_use -= 1;
        }
    }

    fn grow(&mut self) {
        self.keys.push(None);
        self.values.push(None);
        self.prev.push(NIL);
        self.next.push(NIL);
    }

    pub fn remove(&mut self, k: &K) -> Option<V> {
        let i = self.entries.remove(k)?;
        let v = self.values[i].take();
        self.keys[i] = None;
        self.unlink(i);
        self.in_use -= 1;
        v
    }

    pub fn clear(&mut self) {
        self.entries.clear();
        for k in self.keys.iter_mut() {
            *k = None;
        }
        for v in self.values.iter_mut() {
            *v = None;
        }
        self.head = NIL;
        self.tail = NIL;
        self.in_use = 0;
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn evicts_eldest_and_refreshes_on_get() {
        let mut m = LruMap::new(2);
        m.insert(1, "a");
        m.insert(2, "b");
        assert!(m.get(&1).is_some()); // refresh 1
        m.insert(3, "c"); // evicts 2, not 1
        assert!(m.get(&2).is_none());
        assert_eq!(m.get(&1), Some(&"a"));
        assert_eq!(m.get(&3), Some(&"c"));
    }

    #[test]
    fn remove_and_clear() {
        let mut m = LruMap::new(4);
        m.insert(1, "a");
        m.insert(2, "b");
        assert_eq!(m.remove(&1), Some("a"));
        assert!(!m.contains(&1));
        m.insert(3, "c");
        m.clear();
        assert_eq!(m.len(), 0);
        assert_eq!(m.get(&2), None);
    }
}
