//! HTTP client for the crates.io and docs.rs APIs.

use alloc::collections::BTreeMap;
use core::time::Duration;

use reqwest::{Client, Response, StatusCode, Url};
use serde::Deserialize;
use serde::de::DeserializeOwned;

use crate::error::{Error, Result};
use crate::html::{html_to_text, truncate_chars};
use crate::model::{
    CrateDependenciesOutput, CrateDependency, CrateDocs, CrateDocumentation, CrateInfo,
    CrateReadme, CrateSummary, CrateVersion, CrateVersionsOutput, SearchCratesOutput,
};

const CRATES_IO_URL: &str = "https://crates.io";
const DOCS_RS_URL: &str = "https://docs.rs";
const MAX_CRATE_NAME_LEN: usize = 64;
const MAX_VERSION_LEN: usize = 128;
const MAX_QUERY_LEN: usize = 512;
const MAX_DOCS_PAGE_LEN: usize = 512;
const MAX_CONTENT_CHARS: usize = 200_000;

#[derive(Debug, Deserialize)]
struct SearchResponse {
    crates: Vec<SearchCrate>,
}

#[derive(Debug, Deserialize)]
struct SearchCrate {
    name: String,
    max_version: String,
    description: Option<String>,
    downloads: u64,
}

#[derive(Debug, Deserialize)]
struct CrateResponse {
    #[serde(rename = "crate")]
    crate_data: CrateData,
    #[serde(default)]
    versions: Vec<VersionData>,
}

#[derive(Debug, Deserialize)]
struct CrateData {
    name: String,
    max_version: String,
    max_stable_version: Option<String>,
    description: Option<String>,
    documentation: Option<String>,
    homepage: Option<String>,
    repository: Option<String>,
    downloads: u64,
    recent_downloads: Option<u64>,
    created_at: String,
    updated_at: String,
    #[serde(default)]
    keywords: Vec<String>,
    #[serde(default)]
    categories: Vec<String>,
}

#[derive(Debug, Deserialize)]
struct VersionData {
    num: String,
    created_at: String,
    downloads: u64,
    yanked: bool,
    license: Option<String>,
    #[serde(default)]
    features: BTreeMap<String, Vec<String>>,
}

#[derive(Debug, Deserialize)]
struct DependenciesResponse {
    #[serde(default)]
    dependencies: Vec<DependencyData>,
}

#[derive(Debug, Deserialize)]
struct DependencyData {
    crate_id: String,
    req: String,
    optional: bool,
    default_features: bool,
    #[serde(default)]
    features: Vec<String>,
    target: Option<String>,
    kind: String,
}

#[derive(Debug, Deserialize)]
struct ApiErrorBody {
    errors: Vec<ApiErrorItem>,
}

#[derive(Debug, Deserialize)]
struct ApiErrorItem {
    detail: String,
}

/// Async client for crates.io and docs.rs.
#[derive(Debug, Clone)]
pub struct RegistryClient {
    http: Client,
    crates_io_base: Url,
    docs_rs_base: Url,
}

impl RegistryClient {
    /// Create a client using the public crates.io and docs.rs endpoints.
    ///
    /// # Errors
    ///
    /// Returns an error if the HTTP client cannot be constructed.
    pub fn new() -> Result<Self> {
        Self::with_base_urls(CRATES_IO_URL, DOCS_RS_URL)
    }

    /// Create a client with custom service base URLs.
    ///
    /// This is primarily useful for testing against local mock servers.
    ///
    /// # Errors
    ///
    /// Returns an error if either URL is invalid or the HTTP client cannot be
    /// constructed.
    pub fn with_base_urls(crates_io_base: &str, docs_rs_base: &str) -> Result<Self> {
        let http = Client::builder()
            .user_agent(format!(
                "{}/{}",
                env!("CARGO_PKG_NAME"),
                env!("CARGO_PKG_VERSION")
            ))
            .connect_timeout(Duration::from_secs(10))
            .timeout(Duration::from_secs(30))
            .redirect(reqwest::redirect::Policy::limited(10))
            .build()?;

        let crates_io_base = Url::parse(crates_io_base).map_err(|error| {
            Error::InvalidInput(format!(
                "invalid crates.io base URL '{crates_io_base}': {error}"
            ))
        })?;
        let docs_rs_base = Url::parse(docs_rs_base).map_err(|error| {
            Error::InvalidInput(format!(
                "invalid docs.rs base URL '{docs_rs_base}': {error}"
            ))
        })?;

        Ok(Self {
            http,
            crates_io_base,
            docs_rs_base,
        })
    }

    fn build_url(base: &Url, segments: &[&str]) -> Result<Url> {
        let mut url = base.clone();
        {
            let mut path = url.path_segments_mut().map_err(|()| {
                Error::InvalidInput(format!("base URL cannot be used as a base: {base}"))
            })?;
            path.pop_if_empty();
            for segment in segments {
                path.push(segment);
            }
        }
        Ok(url)
    }

    fn api_error(service: &'static str, status: StatusCode, body: &str) -> Error {
        let message = serde_json::from_str::<ApiErrorBody>(body)
            .ok()
            .and_then(|parsed| parsed.errors.into_iter().next())
            .map_or_else(
                || {
                    let text = body.trim();
                    if text.is_empty() {
                        format!("HTTP {}", status.as_u16())
                    } else {
                        text.chars().take(300).collect()
                    }
                },
                |item| item.detail,
            );
        Error::Api {
            service,
            status: status.as_u16(),
            message,
        }
    }

    async fn send(
        &self,
        request: reqwest::RequestBuilder,
        service: &'static str,
        not_found: impl FnOnce() -> Error,
    ) -> Result<Response> {
        let response = request.send().await?;
        let status = response.status();
        if status == StatusCode::NOT_FOUND {
            return Err(not_found());
        }
        if !status.is_success() {
            let body = response.text().await.unwrap_or_default();
            return Err(Self::api_error(service, status, &body));
        }
        Ok(response)
    }

    async fn get_json<T: DeserializeOwned>(
        &self,
        url: Url,
        service: &'static str,
        not_found: impl FnOnce() -> Error,
    ) -> Result<T> {
        let response = self.send(self.http.get(url), service, not_found).await?;
        let bytes = response.bytes().await?;
        serde_json::from_slice(&bytes).map_err(|source| Error::Decode { service, source })
    }

    async fn get_crate_response(&self, name: &str) -> Result<CrateResponse> {
        let name = validate_crate_name(name)?;
        let url = Self::build_url(&self.crates_io_base, &["api", "v1", "crates", &name])?;
        self.get_json(url, "crates.io", || Error::CrateNotFound(name))
            .await
    }

    fn latest_version(crate_data: &CrateData) -> String {
        crate_data
            .max_stable_version
            .as_deref()
            .filter(|version| !version.is_empty())
            .unwrap_or(&crate_data.max_version)
            .to_owned()
    }

    fn validate_requested_version(
        response: &CrateResponse,
        name: &str,
        version: &str,
    ) -> Result<String> {
        let version = validate_version(version)?;
        let exists =
            response.versions.is_empty() || response.versions.iter().any(|v| v.num == version);
        if exists {
            Ok(version)
        } else {
            Err(Error::VersionNotFound {
                name: name.to_owned(),
                version,
            })
        }
    }

    /// Search for crates on crates.io.
    ///
    /// # Errors
    ///
    /// Returns an error if the query or limit is invalid, or if the request
    /// fails.
    pub async fn search_crates(&self, query: &str, limit: usize) -> Result<SearchCratesOutput> {
        let query = query.trim();
        if query.is_empty() {
            return Err(Error::InvalidInput(
                "search query cannot be empty".to_owned(),
            ));
        }
        if query.chars().count() > MAX_QUERY_LEN {
            return Err(Error::InvalidInput(format!(
                "search query cannot exceed {MAX_QUERY_LEN} characters"
            )));
        }
        if !(1..=100).contains(&limit) {
            return Err(Error::InvalidInput(
                "limit must be between 1 and 100".to_owned(),
            ));
        }

        let mut url = Self::build_url(&self.crates_io_base, &["api", "v1", "crates"])?;
        url.query_pairs_mut()
            .append_pair("q", query)
            .append_pair("per_page", &limit.to_string())
            .append_pair("sort", "relevance");

        let response: SearchResponse = self
            .get_json(url, "crates.io", || Error::Api {
                service: "crates.io",
                status: StatusCode::NOT_FOUND.as_u16(),
                message: "search endpoint not found".to_owned(),
            })
            .await?;

        let crates = response
            .crates
            .into_iter()
            .map(|item| CrateSummary {
                name: item.name,
                max_version: item.max_version,
                description: item.description,
                downloads: item.downloads,
            })
            .collect::<Vec<_>>();
        let returned = crates.len();

        Ok(SearchCratesOutput {
            query: query.to_owned(),
            limit,
            returned,
            crates,
        })
    }

    /// Get detailed information about a crate from crates.io.
    ///
    /// # Errors
    ///
    /// Returns an error if the crate name is invalid, the crate is not found,
    /// or the request fails.
    pub async fn get_crate_info(&self, name: &str) -> Result<CrateInfo> {
        let response = self.get_crate_response(name).await?;
        let crate_data = response.crate_data;
        let version = Self::latest_version(&crate_data);
        let license = response
            .versions
            .iter()
            .find(|item| item.num == version)
            .and_then(|item| item.license.clone());
        let docs_rs_url =
            Self::build_url(&self.docs_rs_base, &[&crate_data.name, &version])?.to_string();

        Ok(CrateInfo {
            name: crate_data.name,
            version,
            max_version: crate_data.max_version,
            max_stable_version: crate_data.max_stable_version,
            description: crate_data.description,
            documentation: crate_data.documentation,
            docs_rs_url,
            homepage: crate_data.homepage,
            repository: crate_data.repository,
            license,
            keywords: crate_data.keywords,
            categories: crate_data.categories,
            downloads: crate_data.downloads,
            recent_downloads: crate_data.recent_downloads,
            created_at: crate_data.created_at,
            updated_at: crate_data.updated_at,
        })
    }

    /// List published versions of a crate.
    ///
    /// # Errors
    ///
    /// Returns an error if the crate name or limit is invalid, the crate is
    /// not found, or the request fails.
    pub async fn get_crate_versions(
        &self,
        name: &str,
        limit: usize,
    ) -> Result<CrateVersionsOutput> {
        if !(1..=100).contains(&limit) {
            return Err(Error::InvalidInput(
                "limit must be between 1 and 100".to_owned(),
            ));
        }
        let response = self.get_crate_response(name).await?;
        let total_versions = response.versions.len();
        let versions = response
            .versions
            .into_iter()
            .take(limit)
            .map(|item| CrateVersion {
                num: item.num,
                created_at: item.created_at,
                downloads: item.downloads,
                yanked: item.yanked,
                license: item.license,
                features: item.features,
            })
            .collect::<Vec<_>>();
        let returned = versions.len();

        Ok(CrateVersionsOutput {
            name: validate_crate_name(name)?,
            total_versions,
            returned,
            versions,
        })
    }

    /// Get dependencies for a crate version, defaulting to the latest version.
    ///
    /// # Errors
    ///
    /// Returns an error if the crate name or version is invalid, the crate or
    /// version is not found, or the request fails.
    pub async fn get_crate_dependencies(
        &self,
        name: &str,
        version: Option<&str>,
    ) -> Result<CrateDependenciesOutput> {
        let name = validate_crate_name(name)?;
        let version = match version {
            Some(version) => {
                let response = self.get_crate_response(&name).await?;
                Self::validate_requested_version(&response, &name, version)?
            }
            None => Self::latest_version(&self.get_crate_response(&name).await?.crate_data),
        };

        let url = Self::build_url(
            &self.crates_io_base,
            &["api", "v1", "crates", &name, &version, "dependencies"],
        )?;
        let response: DependenciesResponse = self
            .get_json(url, "crates.io", || Error::VersionNotFound {
                name: name.clone(),
                version: version.clone(),
            })
            .await?;

        let dependencies = response
            .dependencies
            .into_iter()
            .map(|item| CrateDependency {
                name: item.crate_id,
                req: item.req,
                kind: item.kind,
                optional: item.optional,
                default_features: item.default_features,
                features: item.features,
                target: item.target,
            })
            .collect::<Vec<_>>();
        let total_dependencies = dependencies.len();

        Ok(CrateDependenciesOutput {
            name,
            version,
            total_dependencies,
            dependencies,
        })
    }

    /// Get documentation links from docs.rs and metadata from crates.io.
    ///
    /// # Errors
    ///
    /// Returns an error if the crate name or version is invalid, the crate or
    /// version is not found, or a request fails.
    pub async fn get_crate_documentation(
        &self,
        name: &str,
        version: Option<&str>,
    ) -> Result<CrateDocumentation> {
        let name = validate_crate_name(name)?;
        let response = self.get_crate_response(&name).await?;
        let version = match version {
            Some(version) => Self::validate_requested_version(&response, &name, version)?,
            None => Self::latest_version(&response.crate_data),
        };
        let crate_data = response.crate_data;

        let crate_page_url = Self::build_url(&self.docs_rs_base, &["crate", &name, &version])?;
        let docs_rs_url = Self::build_url(&self.docs_rs_base, &[&name, &version])?;
        let docs_response = self.http.get(docs_rs_url.clone()).send().await?;
        let docs_status = docs_response.status();
        let docs_rs_available = if docs_status.is_success() {
            true
        } else if docs_status == StatusCode::NOT_FOUND {
            false
        } else {
            let body = docs_response.text().await.unwrap_or_default();
            return Err(Self::api_error("docs.rs", docs_status, &body));
        };

        let docs_rs_url = docs_rs_url.to_string();
        let docs_rs_latest_url = Self::build_url(&self.docs_rs_base, &[&name])?.to_string();
        let readme_url = Self::build_url(
            &self.crates_io_base,
            &["api", "v1", "crates", &name, &version, "readme"],
        )?
        .to_string();

        Ok(CrateDocumentation {
            name,
            version,
            docs_rs_available,
            docs_rs_url,
            docs_rs_crate_page_url: crate_page_url.to_string(),
            docs_rs_latest_url,
            readme_url,
            custom_documentation: crate_data.documentation,
            homepage: crate_data.homepage,
            repository: crate_data.repository,
        })
    }

    /// Get the readme for a crate version as plain text.
    ///
    /// # Errors
    ///
    /// Returns an error if the crate name, version, or `max_chars` is invalid,
    /// the crate, version, or readme is not found, or the request fails.
    pub async fn get_crate_readme(
        &self,
        name: &str,
        version: Option<&str>,
        max_chars: usize,
    ) -> Result<CrateReadme> {
        if !(1..=MAX_CONTENT_CHARS).contains(&max_chars) {
            return Err(Error::InvalidInput(
                "max_chars must be between 1 and 200000".to_owned(),
            ));
        }
        let name = validate_crate_name(name)?;
        let response = self.get_crate_response(&name).await?;
        let version = match version {
            Some(version) => Self::validate_requested_version(&response, &name, version)?,
            None => Self::latest_version(&response.crate_data),
        };

        let url = Self::build_url(
            &self.crates_io_base,
            &["api", "v1", "crates", &name, &version, "readme"],
        )?;
        let response = self
            .send(self.http.get(url), "crates.io", || Error::ReadmeNotFound {
                name: name.clone(),
                version: version.clone(),
            })
            .await?;
        let html = response.text().await?;
        let text = html_to_text(&html);
        let (content, truncated) = truncate_chars(&text, max_chars);

        Ok(CrateReadme {
            name,
            version,
            content,
            truncated,
        })
    }

    /// Fetch a documentation page for a crate version live from docs.rs.
    ///
    /// The page is fetched on every call and converted from docs.rs HTML to
    /// plain text. When `page` is `None`, `index.html` is fetched.
    ///
    /// # Errors
    ///
    /// Returns an error if the crate name, version, page, or `max_chars` is
    /// invalid, the crate, version, or page is not found, or the request fails.
    pub async fn get_crate_docs(
        &self,
        name: &str,
        version: Option<&str>,
        page: Option<&str>,
        max_chars: usize,
    ) -> Result<CrateDocs> {
        if !(1..=MAX_CONTENT_CHARS).contains(&max_chars) {
            return Err(Error::InvalidInput(
                "max_chars must be between 1 and 200000".to_owned(),
            ));
        }
        let name = validate_crate_name(name)?;
        let page = validate_docs_page(page)?;
        let response = self.get_crate_response(&name).await?;
        let version = match version {
            Some(version) => Self::validate_requested_version(&response, &name, version)?,
            None => Self::latest_version(&response.crate_data),
        };

        let ident = name.replace('-', "_");
        let mut segments = alloc::vec![name.as_str(), version.as_str(), ident.as_str()];
        segments.extend(page.split('/'));
        let url = Self::build_url(&self.docs_rs_base, &segments)?;
        let response = self
            .send(self.http.get(url.clone()), "docs.rs", || {
                Error::DocsNotFound {
                    name: name.clone(),
                    version: version.clone(),
                    page: page.clone(),
                }
            })
            .await?;
        let html = response.text().await?;
        let text = html_to_text(extract_main_html(&html));
        let (content, truncated) = truncate_chars(&text, max_chars);

        Ok(CrateDocs {
            name,
            version,
            page,
            url: url.to_string(),
            content,
            truncated,
        })
    }
}

/// Extract the `<main>` portion of a docs.rs page when present.
fn extract_main_html(html: &str) -> &str {
    let Some((_, after_open)) = html.split_once("<main") else {
        return html;
    };
    let Some((_, after_tag)) = after_open.split_once('>') else {
        return html;
    };
    after_tag
        .split_once("</main>")
        .map_or(after_tag, |(main, _)| main)
}

fn validate_docs_page(page: Option<&str>) -> Result<String> {
    let page = page.map_or("index.html", str::trim);
    if page.is_empty() {
        return Err(Error::InvalidInput(
            "documentation page cannot be empty".to_owned(),
        ));
    }
    if page.len() > MAX_DOCS_PAGE_LEN {
        return Err(Error::InvalidInput(format!(
            "documentation page cannot exceed {MAX_DOCS_PAGE_LEN} characters"
        )));
    }
    let valid = page
        .chars()
        .all(|ch| ch.is_ascii_alphanumeric() || matches!(ch, '-' | '_' | '.' | '/'));
    let segments_valid = page
        .split('/')
        .all(|segment| !segment.is_empty() && segment != "." && segment != "..");
    if !valid || !segments_valid {
        return Err(Error::InvalidInput(format!(
            "invalid documentation page '{page}'"
        )));
    }
    Ok(page.to_owned())
}

fn validate_crate_name(name: &str) -> Result<String> {
    let trimmed = name.trim();
    if trimmed.is_empty() {
        return Err(Error::InvalidInput("crate name cannot be empty".to_owned()));
    }
    if trimmed.len() > MAX_CRATE_NAME_LEN {
        return Err(Error::InvalidInput(format!(
            "crate name cannot exceed {MAX_CRATE_NAME_LEN} characters"
        )));
    }
    let valid = trimmed
        .chars()
        .all(|ch| ch.is_ascii_alphanumeric() || matches!(ch, '-' | '_'));
    if !valid {
        return Err(Error::InvalidInput(format!(
            "invalid crate name '{trimmed}': only ASCII letters, digits, '-' and '_' are allowed"
        )));
    }
    Ok(trimmed.to_owned())
}

fn validate_version(version: &str) -> Result<String> {
    let trimmed = version.trim();
    if trimmed.is_empty() {
        return Err(Error::InvalidInput("version cannot be empty".to_owned()));
    }
    if trimmed.len() > MAX_VERSION_LEN {
        return Err(Error::InvalidInput(format!(
            "version cannot exceed {MAX_VERSION_LEN} characters"
        )));
    }
    let valid = trimmed
        .chars()
        .all(|ch| ch.is_ascii_alphanumeric() || matches!(ch, '.' | '-' | '+' | '_'));
    if !valid {
        return Err(Error::InvalidInput(format!("invalid version '{trimmed}'")));
    }
    Ok(trimmed.to_owned())
}

#[cfg(test)]
mod tests {
    use super::RegistryClient;
    use crate::error::Error;
    use crate::test_support::MockServer;

    #[tokio::test]
    async fn searches_crates_and_encodes_query() {
        let mock = MockServer::start().await;
        let client = mock.client();
        let output = client.search_crates("http client", 5).await.unwrap();
        assert_eq!(output.query, "http client");
        assert_eq!(output.limit, 5);
        assert_eq!(output.returned, 1);
        assert_eq!(output.crates.first().unwrap().name, "reqwest");
    }

    #[tokio::test]
    async fn rejects_invalid_search_inputs() {
        let mock = MockServer::start().await;
        let client = mock.client();
        assert!(matches!(
            client.search_crates("  ", 10).await.unwrap_err(),
            Error::InvalidInput(_)
        ));
        assert!(matches!(
            client.search_crates("serde", 0).await.unwrap_err(),
            Error::InvalidInput(_)
        ));
        assert!(matches!(
            client.search_crates("serde", 101).await.unwrap_err(),
            Error::InvalidInput(_)
        ));
    }

    #[tokio::test]
    async fn gets_crate_info() {
        let mock = MockServer::start().await;
        let client = mock.client();
        let info = client.get_crate_info("demo").await.unwrap();
        assert_eq!(info.name, "demo");
        assert_eq!(info.version, "1.2.3");
        assert_eq!(info.license.as_deref(), Some("MIT"));
        assert_eq!(info.keywords, vec!["demo", "testing"]);
        assert_eq!(info.categories, vec!["testing"]);
        assert_eq!(info.recent_downloads, Some(56));
        assert!(info.docs_rs_url.ends_with("/demo/1.2.3"));
    }

    #[tokio::test]
    async fn maps_not_found_and_api_errors_and_decode_errors() {
        let mock = MockServer::start().await;
        let client = mock.client();
        assert!(matches!(
            client.get_crate_info("missing").await.unwrap_err(),
            Error::CrateNotFound(name) if name == "missing"
        ));
        assert!(matches!(
            client.get_crate_info("broken").await.unwrap_err(),
            Error::Api {
                service: "crates.io",
                status: 500,
                message,
            } if message == "boom"
        ));
        assert!(matches!(
            client.get_crate_info("invalid").await.unwrap_err(),
            Error::Decode {
                service: "crates.io",
                ..
            }
        ));
    }

    #[tokio::test]
    async fn rejects_invalid_crate_names_and_versions() {
        let mock = MockServer::start().await;
        let client = mock.client();
        assert!(matches!(
            client.get_crate_info("").await.unwrap_err(),
            Error::InvalidInput(_)
        ));
        assert!(matches!(
            client.get_crate_info("../etc").await.unwrap_err(),
            Error::InvalidInput(_)
        ));
        assert!(matches!(
            client
                .get_crate_dependencies("demo", Some("bad version"))
                .await
                .unwrap_err(),
            Error::InvalidInput(_)
        ));
        assert!(matches!(
            client
                .get_crate_dependencies("demo", Some("9.9.9"))
                .await
                .unwrap_err(),
            Error::VersionNotFound { .. }
        ));
    }

    #[tokio::test]
    async fn lists_versions_with_limit() {
        let mock = MockServer::start().await;
        let client = mock.client();
        let output = client.get_crate_versions("demo", 1).await.unwrap();
        assert_eq!(output.name, "demo");
        assert_eq!(output.total_versions, 2);
        assert_eq!(output.returned, 1);
        assert_eq!(output.versions.first().unwrap().num, "1.2.3");
        assert!(matches!(
            client.get_crate_versions("demo", 0).await.unwrap_err(),
            Error::InvalidInput(_)
        ));
    }

    #[tokio::test]
    async fn resolves_dependencies_for_latest_and_explicit_version() {
        let mock = MockServer::start().await;
        let client = mock.client();
        let latest = client.get_crate_dependencies("demo", None).await.unwrap();
        assert_eq!(latest.version, "1.2.3");
        assert_eq!(latest.total_dependencies, 1);
        let dependency = latest.dependencies.first().unwrap();
        assert_eq!(dependency.name, "serde");
        assert_eq!(dependency.kind, "normal");
        assert_eq!(dependency.features, vec!["derive"]);

        let explicit = client
            .get_crate_dependencies("demo", Some("1.2.3"))
            .await
            .unwrap();
        assert_eq!(explicit.version, "1.2.3");
    }

    #[tokio::test]
    async fn gets_documentation_links_and_availability() {
        let mock = MockServer::start().await;
        let client = mock.client();
        let docs = client.get_crate_documentation("demo", None).await.unwrap();
        assert_eq!(docs.version, "1.2.3");
        assert!(docs.docs_rs_available);
        assert!(docs.docs_rs_url.ends_with("/demo/1.2.3"));
        assert!(docs.docs_rs_crate_page_url.ends_with("/crate/demo/1.2.3"));
        assert_eq!(
            docs.custom_documentation.as_deref(),
            Some("https://example.com/custom-docs")
        );

        let not_built = client
            .get_crate_documentation("demo", Some("1.2.2"))
            .await
            .unwrap();
        assert!(!not_built.docs_rs_available);
        assert_eq!(not_built.version, "1.2.2");
    }

    #[tokio::test]
    async fn gets_docs_content_live_and_truncates() {
        let mock = MockServer::start().await;
        let client = mock.client();
        let docs = client
            .get_crate_docs("demo", None, None, 1000)
            .await
            .unwrap();
        assert_eq!(docs.version, "1.2.3");
        assert_eq!(docs.page, "index.html");
        assert!(!docs.truncated);
        assert!(docs.content.contains("Demo docs"));
        assert!(docs.content.contains("Live docs for demo."));
        assert!(!docs.content.contains("Navigation noise"));
        assert!(!docs.content.contains("<h1>"));

        let short = client.get_crate_docs("demo", None, None, 4).await.unwrap();
        assert!(short.truncated);
        assert_eq!(short.content.chars().count(), 4);

        assert!(matches!(
            client
                .get_crate_docs("demo", None, Some("missing.html"), 1000)
                .await
                .unwrap_err(),
            Error::DocsNotFound { .. }
        ));
        assert!(matches!(
            client
                .get_crate_docs("demo", None, Some("../etc/passwd"), 1000)
                .await
                .unwrap_err(),
            Error::InvalidInput(_)
        ));
        assert!(matches!(
            client
                .get_crate_docs("demo", None, Some("/index.html"), 1000)
                .await
                .unwrap_err(),
            Error::InvalidInput(_)
        ));
        assert!(matches!(
            client
                .get_crate_docs("demo", None, None, 0)
                .await
                .unwrap_err(),
            Error::InvalidInput(_)
        ));
    }

    #[tokio::test]
    async fn gets_readme_as_plain_text_and_truncates() {
        let mock = MockServer::start().await;
        let client = mock.client();
        let readme = client.get_crate_readme("demo", None, 1000).await.unwrap();
        assert_eq!(readme.version, "1.2.3");
        assert!(!readme.truncated);
        assert!(readme.content.contains("Demo & Co"));
        assert!(readme.content.contains("Hello world"));
        assert!(!readme.content.contains("<h1>"));

        let short = client.get_crate_readme("demo", None, 4).await.unwrap();
        assert!(short.truncated);
        assert_eq!(short.content.chars().count(), 4);
        assert!(matches!(
            client.get_crate_readme("demo", None, 0).await.unwrap_err(),
            Error::InvalidInput(_)
        ));
    }

    #[test]
    fn constructs_client_with_invalid_base_urls() {
        assert!(matches!(
            RegistryClient::with_base_urls("not a url", "https://docs.rs").unwrap_err(),
            Error::InvalidInput(_)
        ));
        assert!(matches!(
            RegistryClient::with_base_urls("https://crates.io", "not a url").unwrap_err(),
            Error::InvalidInput(_)
        ));
    }
}
