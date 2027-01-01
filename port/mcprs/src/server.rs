//! MCP server implementation for crates.io and docs.rs tools.

use alloc::sync::Arc;
use rmcp::handler::server::wrapper::Parameters;
use rmcp::{Json, ServerHandler, tool, tool_handler, tool_router};

use crate::client::RegistryClient;
use crate::error::Error;
use crate::model::{
    CrateDependenciesOutput, CrateDocs, CrateDocsParams, CrateDocumentation, CrateInfo,
    CrateNameParams, CrateReadme, CrateReadmeParams, CrateVersionParams, CrateVersionsOutput,
    CrateVersionsParams, SearchCratesOutput, SearchCratesParams,
};

const DEFAULT_SEARCH_LIMIT: usize = 10;
const MAX_SEARCH_LIMIT: usize = 100;
const DEFAULT_VERSIONS_LIMIT: usize = 20;
const MAX_VERSIONS_LIMIT: usize = 100;
const DEFAULT_CONTENT_CHARS: usize = 20_000;
const MAX_CONTENT_CHARS: usize = 200_000;

/// MCP server exposing crates.io and docs.rs tools.
#[derive(Debug, Clone)]
pub struct McprsServer {
    client: Arc<RegistryClient>,
}

#[tool_router]
impl McprsServer {
    /// Create a server using the public crates.io and docs.rs endpoints.
    ///
    /// # Errors
    ///
    /// Returns an error if the HTTP client cannot be constructed.
    pub fn new() -> Result<Self, Error> {
        Ok(Self::with_client(RegistryClient::new()?))
    }

    /// Create a server backed by a specific registry client.
    #[must_use]
    pub fn with_client(client: RegistryClient) -> Self {
        Self {
            client: Arc::new(client),
        }
    }

    #[tool(
        name = "search_crates",
        description = "Search crates on crates.io by name or keyword, returning matching crates \
            with descriptions and download counts."
    )]
    async fn search_crates(
        &self,
        Parameters(params): Parameters<SearchCratesParams>,
    ) -> Result<Json<SearchCratesOutput>, String> {
        let limit = resolve_limit(
            params.limit,
            DEFAULT_SEARCH_LIMIT,
            MAX_SEARCH_LIMIT,
            "limit",
        )?;
        self.client
            .search_crates(&params.query, limit)
            .await
            .map(Json)
            .map_err(|error| error.to_string())
    }

    #[tool(
        name = "get_crate_info",
        description = "Get detailed crates.io information for a crate: description, latest version, \
            docs.rs link, homepage, repository, license, keywords, categories, and downloads."
    )]
    async fn get_crate_info(
        &self,
        Parameters(params): Parameters<CrateNameParams>,
    ) -> Result<Json<CrateInfo>, String> {
        self.client
            .get_crate_info(&params.name)
            .await
            .map(Json)
            .map_err(|error| error.to_string())
    }

    #[tool(
        name = "get_crate_versions",
        description = "List published versions of a crate from crates.io, including publication \
            dates, download counts, yank status, licenses, and feature flags."
    )]
    async fn get_crate_versions(
        &self,
        Parameters(params): Parameters<CrateVersionsParams>,
    ) -> Result<Json<CrateVersionsOutput>, String> {
        let limit = resolve_limit(
            params.limit,
            DEFAULT_VERSIONS_LIMIT,
            MAX_VERSIONS_LIMIT,
            "limit",
        )?;
        self.client
            .get_crate_versions(&params.name, limit)
            .await
            .map(Json)
            .map_err(|error| error.to_string())
    }

    #[tool(
        name = "get_crate_dependencies",
        description = "Get the dependencies of a crate version from crates.io. If no version is \
            specified, the latest stable version is used."
    )]
    async fn get_crate_dependencies(
        &self,
        Parameters(params): Parameters<CrateVersionParams>,
    ) -> Result<Json<CrateDependenciesOutput>, String> {
        self.client
            .get_crate_dependencies(&params.name, params.version.as_deref())
            .await
            .map(Json)
            .map_err(|error| error.to_string())
    }

    #[tool(
        name = "get_crate_documentation",
        description = "Get docs.rs documentation links and availability for a crate version, \
            together with custom documentation, homepage, repository, and readme links from \
            crates.io. If no version is specified, the latest stable version is used."
    )]
    async fn get_crate_documentation(
        &self,
        Parameters(params): Parameters<CrateVersionParams>,
    ) -> Result<Json<CrateDocumentation>, String> {
        self.client
            .get_crate_documentation(&params.name, params.version.as_deref())
            .await
            .map(Json)
            .map_err(|error| error.to_string())
    }

    #[tool(
        name = "get_crate_readme",
        description = "Get the readme for a crate version as plain text. If no version is \
            specified, the latest stable version is used. The result is truncated to max_chars."
    )]
    async fn get_crate_readme(
        &self,
        Parameters(params): Parameters<CrateReadmeParams>,
    ) -> Result<Json<CrateReadme>, String> {
        let max_chars = resolve_limit(
            params.max_chars,
            DEFAULT_CONTENT_CHARS,
            MAX_CONTENT_CHARS,
            "max_chars",
        )?;
        self.client
            .get_crate_readme(&params.name, params.version.as_deref(), max_chars)
            .await
            .map(Json)
            .map_err(|error| error.to_string())
    }

    #[tool(
        name = "get_crate_docs",
        description = "Fetch a documentation page for a crate version live from docs.rs as plain \
            text. If no version is specified, the latest stable version is used. The page path \
            defaults to index.html. The result is truncated to max_chars."
    )]
    async fn get_crate_docs(
        &self,
        Parameters(params): Parameters<CrateDocsParams>,
    ) -> Result<Json<CrateDocs>, String> {
        let max_chars = resolve_limit(
            params.max_chars,
            DEFAULT_CONTENT_CHARS,
            MAX_CONTENT_CHARS,
            "max_chars",
        )?;
        self.client
            .get_crate_docs(
                &params.name,
                params.version.as_deref(),
                params.page.as_deref(),
                max_chars,
            )
            .await
            .map(Json)
            .map_err(|error| error.to_string())
    }
}

#[allow(clippy::unused_async_trait_impl)]
#[tool_handler(
    name = "mcprs",
    version = "0.1.0",
    instructions = "MCP server for Rust crate discovery and documentation. Use it to search crates.io, inspect crate metadata, versions, and dependencies, and fetch live docs.rs documentation and crate readmes."
)]
impl ServerHandler for McprsServer {}

fn resolve_limit(
    value: Option<usize>,
    default: usize,
    max: usize,
    field: &str,
) -> Result<usize, String> {
    match value {
        None => Ok(default),
        Some(value) if value == 0 || value > max => {
            Err(format!("{field} must be between 1 and {max}"))
        }
        Some(value) => Ok(value),
    }
}

#[cfg(test)]
mod tests {
    use super::McprsServer;
    use crate::model::{
        CrateDocsParams, CrateNameParams, CrateReadmeParams, CrateVersionParams,
        CrateVersionsParams, SearchCratesParams,
    };
    use crate::test_support::MockServer;
    use rmcp::ServerHandler;
    use rmcp::handler::server::wrapper::Parameters;

    const EXPECTED_TOOLS: [&str; 7] = [
        "search_crates",
        "get_crate_info",
        "get_crate_versions",
        "get_crate_dependencies",
        "get_crate_documentation",
        "get_crate_readme",
        "get_crate_docs",
    ];

    #[tokio::test]
    async fn exposes_all_tools_with_schemas_and_server_info() {
        let mock = MockServer::start().await;
        let server = McprsServer::with_client(mock.client());
        let tools = McprsServer::tool_router().list_all();
        assert_eq!(tools.len(), EXPECTED_TOOLS.len());
        for expected in EXPECTED_TOOLS {
            let tool = tools
                .iter()
                .find(|tool| tool.name == expected)
                .expect("expected tool to be registered");
            assert!(tool.description.is_some());
            assert!(tool.output_schema.is_some());
            assert_eq!(
                tool.input_schema.get("type"),
                Some(&serde_json::Value::String("object".to_owned()))
            );
        }

        let info = server.get_info();
        assert_eq!(info.server_info.name, "mcprs");
        assert_eq!(info.server_info.version, env!("CARGO_PKG_VERSION"));
        assert!(info.capabilities.tools.is_some());
        assert!(info.instructions.is_some());
    }

    #[tokio::test]
    async fn tool_calls_return_structured_results() {
        let mock = MockServer::start().await;
        let server = McprsServer::with_client(mock.client());

        let search = server
            .search_crates(Parameters(SearchCratesParams {
                query: "http client".to_owned(),
                limit: Some(5),
            }))
            .await
            .unwrap();
        assert_eq!(search.0.returned, 1);

        let info = server
            .get_crate_info(Parameters(CrateNameParams {
                name: "demo".to_owned(),
            }))
            .await
            .unwrap();
        assert_eq!(info.0.name, "demo");

        let versions = server
            .get_crate_versions(Parameters(CrateVersionsParams {
                name: "demo".to_owned(),
                limit: Some(1),
            }))
            .await
            .unwrap();
        assert_eq!(versions.0.returned, 1);

        let dependencies = server
            .get_crate_dependencies(Parameters(CrateVersionParams {
                name: "demo".to_owned(),
                version: None,
            }))
            .await
            .unwrap();
        assert_eq!(dependencies.0.total_dependencies, 1);

        let docs = server
            .get_crate_documentation(Parameters(CrateVersionParams {
                name: "demo".to_owned(),
                version: None,
            }))
            .await
            .unwrap();
        assert!(docs.0.docs_rs_available);

        let readme = server
            .get_crate_readme(Parameters(CrateReadmeParams {
                name: "demo".to_owned(),
                version: None,
                max_chars: None,
            }))
            .await
            .unwrap();
        assert!(readme.0.content.contains("Hello world"));

        let docs_content = server
            .get_crate_docs(Parameters(CrateDocsParams {
                name: "demo".to_owned(),
                version: None,
                page: None,
                max_chars: None,
            }))
            .await
            .unwrap();
        assert!(docs_content.0.content.contains("Demo docs"));
    }

    #[tokio::test]
    async fn tool_calls_validate_limits_and_propagate_errors() {
        let mock = MockServer::start().await;
        let server = McprsServer::with_client(mock.client());

        let error = server
            .search_crates(Parameters(SearchCratesParams {
                query: "demo".to_owned(),
                limit: Some(0),
            }))
            .await
            .err()
            .unwrap();
        assert!(error.contains("limit must be between 1 and 100"));

        let error = server
            .get_crate_versions(Parameters(CrateVersionsParams {
                name: "demo".to_owned(),
                limit: Some(101),
            }))
            .await
            .err()
            .unwrap();
        assert!(error.contains("limit must be between 1 and 100"));

        let error = server
            .get_crate_readme(Parameters(CrateReadmeParams {
                name: "demo".to_owned(),
                version: None,
                max_chars: Some(0),
            }))
            .await
            .err()
            .unwrap();
        assert!(error.contains("max_chars must be between 1 and 200000"));

        let error = server
            .get_crate_info(Parameters(CrateNameParams {
                name: "missing".to_owned(),
            }))
            .await
            .err()
            .unwrap();
        assert!(error.contains("not found"));
    }
}
