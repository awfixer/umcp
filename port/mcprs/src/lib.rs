//! `mcprs` is a Model Context Protocol server for crates.io and docs.rs.
//!
//! It exposes tools for searching crates, inspecting crate metadata and
//! versions, resolving dependencies, checking docs.rs documentation, and
//! reading crate readmes.

extern crate alloc;

pub mod html;

#[cfg(test)]
mod test_support;

pub mod client;
pub mod error;
pub mod model;
pub mod origin;
pub mod server;

pub use client::RegistryClient;
pub use error::{Error, Result};
pub use server::McprsServer;
