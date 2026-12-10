// SPDX-License-Identifier: GPL-3.0-or-later
//! The guilda-core protocol client of the Tauri chat window (ADR-0003, ADR-0015).
//!
//! It has no Tauri dependency, so it builds and is tested on any OS, including against the protocol's
//! conformance vectors (`tests/conformance.rs`).

pub mod api;
pub mod grants;
pub mod rpc;
pub mod transport;

pub use rpc::{Connection, Error, Notification};
