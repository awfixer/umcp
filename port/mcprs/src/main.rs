//! Command-line entry point for the mcprs MCP server.

extern crate alloc;

use alloc::sync::Arc;
use core::net::{IpAddr, Ipv4Addr, SocketAddr};

use anyhow::{Context, Result};
use axum::Router;
use axum::http::{HeaderValue, header};
use axum::middleware;
use axum::routing::get;
use clap::Parser;
use mcprs::McprsServer;
use mcprs::origin::{OriginGuard, guard_request};
use rmcp::ServiceExt;
use rmcp::transport::stdio;
use rmcp::transport::streamable_http_server::session::local::LocalSessionManager;
use rmcp::transport::streamable_http_server::tower::{
    StreamableHttpServerConfig, StreamableHttpService,
};
use tracing_subscriber::EnvFilter;

#[derive(Debug, Parser)]
#[command(
    name = "mcprs",
    version,
    about = "MCP server for crates.io and docs.rs",
    long_about = "MCP server for searching crates.io, inspecting crate metadata, versions, \
        dependencies, docs.rs documentation, and readmes."
)]
struct Cli {
    /// Serve MCP over Streamable HTTP on an optional port (default: 3000)
    /// instead of stdio.
    #[arg(
        long,
        value_name = "PORT",
        num_args = 0..=1,
        default_missing_value = "3000",
        value_parser = clap::value_parser!(u16).range(0..=65535)
    )]
    http: Option<u16>,

    /// IP address to bind when serving over HTTP.
    #[arg(long, default_value_t = IpAddr::V4(Ipv4Addr::LOCALHOST))]
    host: IpAddr,
}

fn init_tracing() -> Result<()> {
    let filter = EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("info"));
    tracing_subscriber::fmt()
        .with_env_filter(filter)
        .with_writer(std::io::stderr)
        .with_target(false)
        .try_init()
        .map_err(|error| anyhow::anyhow!("failed to initialize tracing subscriber: {error}"))
}

async fn run_http(port: u16, host: IpAddr) -> Result<()> {
    let address = SocketAddr::new(host, port);
    let config = StreamableHttpServerConfig::default()
        .with_legacy_session_mode(false)
        .with_json_response(true)
        .with_allowed_hosts([
            "localhost",
            "127.0.0.1",
            "::1",
            "api.rs.umcp.app",
            "mcprs.fly.dev",
        ]);
    let session_manager = Arc::new(LocalSessionManager::default());
    let service = StreamableHttpService::new(
        || McprsServer::new().map_err(std::io::Error::other),
        session_manager,
        config,
    );
    let guard = Arc::new(OriginGuard::from_env());
    let guarded = Router::new()
        .route_service("/mcp", service)
        .layer(middleware::from_fn_with_state(guard, guard_request));
    let router = Router::new().route("/healthz", get(healthz)).merge(guarded);
    let listener = tokio::net::TcpListener::bind(address)
        .await
        .with_context(|| format!("failed to bind HTTP server to {address}"))?;
    let local_address = listener.local_addr().unwrap_or(address);

    tracing::info!(%local_address, "MCP Streamable HTTP endpoint: http://{local_address}/mcp");
    axum::serve(
        listener,
        router.into_make_service_with_connect_info::<SocketAddr>(),
    )
    .await
    .context("HTTP server failed")
}

async fn healthz() -> ([(header::HeaderName, HeaderValue); 1], &'static str) {
    (
        [(header::CACHE_CONTROL, HeaderValue::from_static("no-store"))],
        "ok",
    )
}

async fn run_stdio() -> Result<()> {
    tracing::info!("starting MCP server over stdio");
    let server = McprsServer::new().context("failed to initialize MCP server")?;
    server
        .serve(stdio())
        .await
        .context("failed to start stdio transport")?
        .waiting()
        .await
        .context("stdio transport failed")?;
    Ok(())
}

#[tokio::main]
async fn main() -> Result<()> {
    let cli = Cli::parse();
    init_tracing()?;

    match cli.http {
        Some(port) => run_http(port, cli.host).await,
        None => run_stdio().await,
    }
}
