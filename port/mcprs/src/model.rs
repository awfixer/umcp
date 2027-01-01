//! Request and response models shared by the client and MCP tools.

use alloc::collections::BTreeMap;

use schemars::JsonSchema;
use serde::{Deserialize, Serialize};

/// Parameters for the `search_crates` tool.
#[derive(Debug, Clone, Deserialize, JsonSchema)]
pub struct SearchCratesParams {
    /// Search query string, for example a crate name or keyword.
    pub query: String,
    /// Maximum number of results to return, between 1 and 100. Defaults to 10.
    #[serde(default)]
    pub limit: Option<usize>,
}

/// Summary of a crate returned by search.
#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct CrateSummary {
    /// Crate name.
    pub name: String,
    /// Latest version published on crates.io.
    pub max_version: String,
    /// Crate description, if provided by the author.
    pub description: Option<String>,
    /// Total number of downloads.
    pub downloads: u64,
}

/// Response from the `search_crates` tool.
#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct SearchCratesOutput {
    /// Query that was executed.
    pub query: String,
    /// Maximum number of results requested.
    pub limit: usize,
    /// Number of crates returned.
    pub returned: usize,
    /// Matching crates.
    pub crates: Vec<CrateSummary>,
}

/// Parameters identifying a single crate.
#[derive(Debug, Clone, Deserialize, JsonSchema)]
pub struct CrateNameParams {
    /// Name of the crate on crates.io.
    pub name: String,
}

/// Parameters for tools that accept an optional crate version.
#[derive(Debug, Clone, Deserialize, JsonSchema)]
pub struct CrateVersionParams {
    /// Name of the crate on crates.io.
    pub name: String,
    /// Specific crate version. Defaults to the latest stable version.
    #[serde(default)]
    pub version: Option<String>,
}

/// Parameters for the `get_crate_versions` tool.
#[derive(Debug, Clone, Deserialize, JsonSchema)]
pub struct CrateVersionsParams {
    /// Name of the crate on crates.io.
    pub name: String,
    /// Maximum number of versions to return, between 1 and 100. Defaults to 20.
    #[serde(default)]
    pub limit: Option<usize>,
}

/// Parameters for the `get_crate_readme` tool.
#[derive(Debug, Clone, Deserialize, JsonSchema)]
pub struct CrateReadmeParams {
    /// Name of the crate on crates.io.
    pub name: String,
    /// Specific crate version. Defaults to the latest stable version.
    #[serde(default)]
    pub version: Option<String>,
    /// Maximum number of text characters to return, between 1 and 200000.
    /// Defaults to 20000.
    #[serde(default)]
    pub max_chars: Option<usize>,
}

/// Parameters for the `get_crate_docs` tool.
#[derive(Debug, Clone, Deserialize, JsonSchema)]
pub struct CrateDocsParams {
    /// Name of the crate on crates.io.
    pub name: String,
    /// Specific crate version. Defaults to the latest stable version.
    #[serde(default)]
    pub version: Option<String>,
    /// Documentation page path relative to the crate's docs.rs root, for
    /// example `index.html` or `de/trait.Deserialize.html`. Defaults to
    /// `index.html`.
    #[serde(default)]
    pub page: Option<String>,
    /// Maximum number of text characters to return, between 1 and 200000.
    /// Defaults to 20000.
    #[serde(default)]
    pub max_chars: Option<usize>,
}

/// Detailed information about a crate on crates.io.
#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct CrateInfo {
    /// Crate name.
    pub name: String,
    /// Latest stable version, or the newest version if no stable release exists.
    pub version: String,
    /// Newest version, including pre-releases.
    pub max_version: String,
    /// Latest stable version reported by crates.io, if any.
    pub max_stable_version: Option<String>,
    /// Crate description, if provided by the author.
    pub description: Option<String>,
    /// Documentation URL configured by the author, if any.
    pub documentation: Option<String>,
    /// Canonical docs.rs URL for the latest version.
    pub docs_rs_url: String,
    /// Homepage URL, if any.
    pub homepage: Option<String>,
    /// Source repository URL, if any.
    pub repository: Option<String>,
    /// License expression for the latest version, if available.
    pub license: Option<String>,
    /// Keywords associated with the crate.
    pub keywords: Vec<String>,
    /// Category slugs associated with the crate.
    pub categories: Vec<String>,
    /// Total number of downloads.
    pub downloads: u64,
    /// Downloads in the recent period reported by crates.io.
    pub recent_downloads: Option<u64>,
    /// Creation timestamp in RFC 3339 format.
    pub created_at: String,
    /// Last update timestamp in RFC 3339 format.
    pub updated_at: String,
}

/// Information about a published crate version.
#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct CrateVersion {
    /// Version number.
    pub num: String,
    /// Publication timestamp in RFC 3339 format.
    pub created_at: String,
    /// Total downloads for this version.
    pub downloads: u64,
    /// Whether this version has been yanked.
    pub yanked: bool,
    /// License expression for this version, if available.
    pub license: Option<String>,
    /// Feature flags defined by this version.
    pub features: BTreeMap<String, Vec<String>>,
}

/// Response from the `get_crate_versions` tool.
#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct CrateVersionsOutput {
    /// Crate name.
    pub name: String,
    /// Total number of published versions.
    pub total_versions: usize,
    /// Number of versions included in this response.
    pub returned: usize,
    /// Published versions, newest first as reported by crates.io.
    pub versions: Vec<CrateVersion>,
}

/// A dependency of a crate version.
#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct CrateDependency {
    /// Dependency crate name.
    pub name: String,
    /// Semver requirement string.
    pub req: String,
    /// Dependency kind: `normal`, `dev`, or `build`.
    pub kind: String,
    /// Whether the dependency is optional.
    pub optional: bool,
    /// Whether default features are enabled.
    pub default_features: bool,
    /// Features requested from the dependency.
    pub features: Vec<String>,
    /// Target platform condition, if any.
    pub target: Option<String>,
}

/// Response from the `get_crate_dependencies` tool.
#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct CrateDependenciesOutput {
    /// Crate name.
    pub name: String,
    /// Crate version whose dependencies were resolved.
    pub version: String,
    /// Number of dependencies returned.
    pub total_dependencies: usize,
    /// Dependencies of the crate version.
    pub dependencies: Vec<CrateDependency>,
}

/// Documentation and project links for a crate, resolved through docs.rs and
/// crates.io.
#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct CrateDocumentation {
    /// Crate name.
    pub name: String,
    /// Resolved crate version.
    pub version: String,
    /// Whether the docs.rs crate page is available for this version.
    pub docs_rs_available: bool,
    /// Link to the documentation on docs.rs for this version.
    pub docs_rs_url: String,
    /// Link to the docs.rs crate page for this version.
    pub docs_rs_crate_page_url: String,
    /// Link to the latest docs.rs documentation.
    pub docs_rs_latest_url: String,
    /// Link to the readme on crates.io for this version.
    pub readme_url: String,
    /// Custom documentation URL configured by the author, if any.
    pub custom_documentation: Option<String>,
    /// Homepage URL, if any.
    pub homepage: Option<String>,
    /// Repository URL, if any.
    pub repository: Option<String>,
}

/// Plain-text readme content for a crate version.
#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct CrateReadme {
    /// Crate name.
    pub name: String,
    /// Resolved crate version.
    pub version: String,
    /// Plain-text readme content, converted from crates.io HTML.
    pub content: String,
    /// Whether the content was truncated to the requested maximum length.
    pub truncated: bool,
}

/// Live documentation content fetched from docs.rs for a crate version.
#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct CrateDocs {
    /// Crate name.
    pub name: String,
    /// Resolved crate version.
    pub version: String,
    /// Documentation page path that was fetched.
    pub page: String,
    /// URL that was fetched from docs.rs.
    pub url: String,
    /// Plain-text documentation content, converted from docs.rs HTML.
    pub content: String,
    /// Whether the content was truncated to the requested maximum length.
    pub truncated: bool,
}
