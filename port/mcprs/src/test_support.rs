//! Shared mock HTTP server for unit tests.

#![allow(clippy::arithmetic_side_effects)]
// Test-only module is private; pub(crate) keeps items visible to sibling tests.
#![allow(clippy::redundant_pub_crate)]

use std::collections::HashMap;

use axum::extract::{Path, Query};
use axum::http::StatusCode;
use axum::response::{Html, IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use serde_json::{Value, json};
use tokio::task::JoinHandle;

use crate::client::RegistryClient;

pub(crate) struct MockServer {
    base_url: String,
    handle: JoinHandle<()>,
}

impl MockServer {
    pub(crate) async fn start() -> Self {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let handle = tokio::spawn(async move {
            drop(axum::serve(listener, router()).await);
        });
        Self {
            base_url: format!("http://{address}"),
            handle,
        }
    }

    pub(crate) fn client(&self) -> RegistryClient {
        RegistryClient::with_base_urls(&self.base_url, &self.base_url).unwrap()
    }
}

impl Drop for MockServer {
    fn drop(&mut self) {
        self.handle.abort();
    }
}

fn crate_json() -> Value {
    json!({
        "crate": {
            "name": "demo",
            "max_version": "1.2.3",
            "max_stable_version": "1.2.3",
            "description": "Demo crate",
            "documentation": "https://example.com/custom-docs",
            "homepage": null,
            "repository": "https://example.com/repo",
            "downloads": 1234,
            "recent_downloads": 56,
            "created_at": "2024-01-01T00:00:00Z",
            "updated_at": "2024-02-01T00:00:00Z",
            "keywords": ["demo", "testing"],
            "categories": ["testing"]
        },
        "versions": [
            {
                "num": "1.2.3",
                "created_at": "2024-02-01T00:00:00Z",
                "downloads": 100,
                "yanked": false,
                "license": "MIT",
                "features": {"default": []}
            },
            {
                "num": "1.2.2",
                "created_at": "2024-01-01T00:00:00Z",
                "downloads": 50,
                "yanked": true,
                "license": "MIT",
                "features": {}
            }
        ]
    })
}

async fn search(query: Query<HashMap<String, String>>) -> Response {
    let valid = query.get("q").map(String::as_str) == Some("http client")
        && query.get("per_page").map(String::as_str) == Some("5")
        && query.get("sort").map(String::as_str) == Some("relevance");
    if valid {
        Json(json!({
            "crates": [{
                "name": "reqwest",
                "max_version": "0.13.6",
                "description": "HTTP client",
                "downloads": 100
            }]
        }))
        .into_response()
    } else {
        (
            StatusCode::BAD_REQUEST,
            Json(json!({"errors": [{"detail": "bad query"}]})),
        )
            .into_response()
    }
}

async fn crate_route(Path(name): Path<String>) -> Response {
    match name.as_str() {
        "demo" => Json(crate_json()).into_response(),
        "broken" => (
            StatusCode::INTERNAL_SERVER_ERROR,
            Json(json!({"errors": [{"detail": "boom"}]})),
        )
            .into_response(),
        "invalid" => Html("not json").into_response(),
        _ => (
            StatusCode::NOT_FOUND,
            Json(json!({"errors": [{"detail": "crate not found"}]})),
        )
            .into_response(),
    }
}

async fn dependencies_route(Path((name, version)): Path<(String, String)>) -> Response {
    if name == "demo" && version == "1.2.3" {
        Json(json!({
            "dependencies": [{
                "crate_id": "serde",
                "req": "^1",
                "optional": false,
                "default_features": true,
                "features": ["derive"],
                "target": null,
                "kind": "normal"
            }]
        }))
        .into_response()
    } else {
        (
            StatusCode::NOT_FOUND,
            Json(json!({"errors": [{"detail": "version not found"}]})),
        )
            .into_response()
    }
}

async fn readme_route(Path((_name, _version)): Path<(String, String)>) -> Html<&'static str> {
    Html("<h1>Demo &amp; Co</h1><p>Hello <b>world</b></p>")
}

async fn docs_root(Path((name, version)): Path<(String, String)>) -> Response {
    if name == "demo" && version == "1.2.3" {
        (StatusCode::OK, "docs page").into_response()
    } else {
        (StatusCode::NOT_FOUND, "not found").into_response()
    }
}

async fn docs_page_route(
    Path((name, version, _ident, path)): Path<(String, String, String, String)>,
) -> Response {
    if name == "demo" && version == "1.2.3" && path == "index.html" {
        Html(
            "<html><body><nav>Navigation noise</nav><main><h1>Demo docs</h1>\
             <p>Live docs for <code>demo</code>.</p></main><script>alert(1)</script></body></html>",
        )
        .into_response()
    } else {
        (StatusCode::NOT_FOUND, "not found").into_response()
    }
}

fn router() -> Router {
    Router::new()
        .route("/api/v1/crates", get(search))
        .route("/api/v1/crates/{name}", get(crate_route))
        .route(
            "/api/v1/crates/{name}/{version}/dependencies",
            get(dependencies_route),
        )
        .route("/api/v1/crates/{name}/{version}/readme", get(readme_route))
        .route("/{name}/{version}", get(docs_root))
        .route("/{name}/{version}/{ident}/{*path}", get(docs_page_route))
}
