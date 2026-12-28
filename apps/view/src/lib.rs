//! `chief-view`: a read-only view of the roadmaps and loops on every machine.
//! The design is `docs/explanation/read-only-view.md`.
//!
//! It answers only `GET`, starts only the three programs [`proc`] lists, and writes
//! only in `~/.chief-view`. `tests/isolation.rs` holds it to that.

pub mod clock;
pub mod config;
pub mod fetch;
pub mod github;
pub mod host;
pub mod http;
pub mod join;
pub mod machine;
pub mod pick;
pub mod proc;
pub mod snapshot;
pub mod tailnet;
pub mod trackers;

pub const VERSION: &str = env!("CARGO_PKG_VERSION");
