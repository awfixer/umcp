//! Error types for the mcprs client and server.

use thiserror::Error;

/// Convenience result type used throughout the crate.
pub type Result<T> = core::result::Result<T, Error>;

/// Errors that can occur while querying crates.io or docs.rs.
#[derive(Debug, Error)]
pub enum Error {
    /// The caller supplied an invalid parameter.
    #[error("invalid input: {0}")]
    InvalidInput(String),

    /// An HTTP request could not be completed.
    #[error("HTTP request failed: {0}")]
    Http(#[from] reqwest::Error),

    /// The requested crate does not exist on crates.io.
    #[error("crate '{0}' was not found on crates.io")]
    CrateNotFound(String),

    /// The requested crate version does not exist on crates.io.
    #[error("version '{version}' of crate '{name}' was not found on crates.io")]
    VersionNotFound {
        /// Crate name.
        name: String,
        /// Requested version.
        version: String,
    },

    /// The requested crate version has no readme available on crates.io.
    #[error("readme for crate '{name}' version '{version}' was not found on crates.io")]
    ReadmeNotFound {
        /// Crate name.
        name: String,
        /// Requested version.
        version: String,
    },

    /// The requested documentation page was not found on docs.rs.
    #[error(
        "documentation page '{page}' for crate '{name}' version '{version}' was not found on docs.rs"
    )]
    DocsNotFound {
        /// Crate name.
        name: String,
        /// Requested version.
        version: String,
        /// Requested documentation page path.
        page: String,
    },

    /// A remote service returned an unsuccessful HTTP status.
    #[error("{service} returned HTTP {status}: {message}")]
    Api {
        /// Service that returned the error, for example `crates.io` or `docs.rs`.
        service: &'static str,
        /// HTTP status code.
        status: u16,
        /// Error message extracted from the response body.
        message: String,
    },

    /// A JSON response could not be decoded.
    #[error("failed to decode {service} response: {source}")]
    Decode {
        /// Service whose response failed to decode.
        service: &'static str,
        /// Underlying JSON error.
        #[source]
        source: serde_json::Error,
    },
}
