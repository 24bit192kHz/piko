//! piko-core — the Rust decision core injected into X alongside the Piko
//! extension. The Kotlin/Java side keeps every hook site and the UI; this core
//! owns the per-response verdicts and the country store, and answers the
//! per-entry question (`nVerdict`) the timeline parse asks.
//!
//! When the library is missing, or an entry has no verdict (a timeline
//! replayed from a cache), the Java side falls back to its own path, so the
//! app behaves exactly like the original build in every case.

pub mod config;
mod countries;
mod country_db;
pub mod engine;
mod lru;
mod scanner;

#[cfg(target_os = "android")]
mod jni_api;
