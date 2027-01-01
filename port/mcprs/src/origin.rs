//! Origin access control for the Streamable HTTP transport.
//!
//! Public deployments run the server on Fly.io behind a Cloudflare Worker.
//! The guard restricts `/mcp` to requests that arrive from Cloudflare's
//! published IP ranges, or from loopback when developing locally, and requires
//! the shared secret header that the Worker injects.

use alloc::sync::Arc;
use alloc::vec::Vec;
use core::net::{IpAddr, SocketAddr};
use std::sync::OnceLock;

use axum::extract::{ConnectInfo, Request, State};
use axum::http::{HeaderValue, StatusCode, header};
use axum::middleware::Next;
use axum::response::{IntoResponse, Response};
use ipnet::IpNet;

/// Header that carries the shared secret between the Worker and this server.
pub const ORIGIN_SECRET_HEADER: &str = "x-mcprs-origin-secret";

/// Environment variable holding the shared secret expected from the Worker.
pub const ORIGIN_SECRET_ENV: &str = "MCPRS_ORIGIN_SECRET";

/// Header set by the Fly.io proxy with the connecting client's IP address.
const FLY_CLIENT_IP_HEADER: &str = "fly-client-ip";

/// Cloudflare's published IP ranges (<https://www.cloudflare.com/ips/>).
const CLOUDFLARE_CIDRS: [&str; 22] = [
    "173.245.48.0/20",
    "103.21.244.0/22",
    "103.22.200.0/22",
    "103.31.4.0/22",
    "141.101.64.0/18",
    "108.162.192.0/18",
    "190.93.240.0/20",
    "188.114.96.0/20",
    "197.234.240.0/22",
    "198.41.128.0/17",
    "162.158.0.0/15",
    "104.16.0.0/13",
    "104.24.0.0/14",
    "172.64.0.0/13",
    "131.0.72.0/22",
    "2400:cb00::/32",
    "2606:4700::/32",
    "2803:f800::/32",
    "2405:b500::/32",
    "2405:8100::/32",
    "2a06:98c0::/29",
    "2c0f:f248::/32",
];

/// Access policy for the HTTP endpoint.
#[derive(Debug, Clone)]
pub struct OriginGuard {
    secret: Option<Arc<str>>,
}

impl OriginGuard {
    /// Build a guard from the process environment.
    ///
    /// When [`ORIGIN_SECRET_ENV`] is unset, only loopback clients are allowed,
    /// which keeps local development working without weakening deployments.
    #[must_use]
    pub fn from_env() -> Self {
        let secret = std::env::var(ORIGIN_SECRET_ENV)
            .ok()
            .filter(|value| !value.is_empty())
            .map(Arc::<str>::from);
        Self { secret }
    }

    /// Build a guard with an explicit shared secret.
    #[must_use]
    pub fn with_secret(secret: impl Into<Arc<str>>) -> Self {
        Self {
            secret: Some(secret.into()),
        }
    }

    /// Decide whether a request from `client_ip` carrying `presented_secret`
    /// may reach the MCP endpoint.
    #[must_use]
    pub fn authorize(&self, client_ip: IpAddr, presented_secret: Option<&str>) -> bool {
        let ip_allowed = client_ip.is_loopback() || is_cloudflare_ip(client_ip);
        if !ip_allowed {
            return false;
        }
        self.secret.as_deref().map_or_else(
            || client_ip.is_loopback(),
            |expected| {
                presented_secret.is_some_and(|presented| {
                    constant_time_eq(presented.as_bytes(), expected.as_bytes())
                })
            },
        )
    }
}

/// Whether `ip` falls inside one of Cloudflare's published ranges.
#[must_use]
pub fn is_cloudflare_ip(ip: IpAddr) -> bool {
    cloudflare_ranges().iter().any(|range| range.contains(&ip))
}

fn cloudflare_ranges() -> &'static [IpNet] {
    static RANGES: OnceLock<Vec<IpNet>> = OnceLock::new();
    RANGES.get_or_init(|| {
        CLOUDFLARE_CIDRS
            .iter()
            .filter_map(|cidr| cidr.parse::<IpNet>().ok())
            .collect()
    })
}

fn constant_time_eq(left: &[u8], right: &[u8]) -> bool {
    if left.len() != right.len() {
        return false;
    }
    let difference = left
        .iter()
        .zip(right.iter())
        .fold(0_u8, |acc, (l, r)| acc | (l ^ r));
    difference == 0
}

fn request_client_ip(request: &Request) -> Option<IpAddr> {
    if let Some(header_value) = request.headers().get(FLY_CLIENT_IP_HEADER) {
        if let Ok(text) = header_value.to_str()
            && let Ok(ip) = text.trim().parse::<IpAddr>()
        {
            return Some(ip);
        }
        return None;
    }
    request
        .extensions()
        .get::<ConnectInfo<SocketAddr>>()
        .map(|info| info.0.ip())
}

/// Axum middleware enforcing [`OriginGuard`] on every request it wraps.
pub async fn guard_request(
    State(guard): State<Arc<OriginGuard>>,
    request: Request,
    next: Next,
) -> Response {
    let client_ip = request_client_ip(&request);
    let presented_secret = request
        .headers()
        .get(ORIGIN_SECRET_HEADER)
        .and_then(|value| value.to_str().ok());
    let allowed = client_ip.is_some_and(|ip| guard.authorize(ip, presented_secret));
    if !allowed {
        return (StatusCode::FORBIDDEN, "forbidden").into_response();
    }
    let mut response = next.run(request).await;
    response
        .headers_mut()
        .insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    response
}

#[cfg(test)]
mod tests {
    use super::{ORIGIN_SECRET_HEADER, OriginGuard, guard_request, is_cloudflare_ip};
    use alloc::sync::Arc;
    use axum::Router;
    use axum::body::Body;
    use axum::http::{Request, StatusCode, header};
    use axum::middleware;
    use axum::routing::get;
    use core::net::{IpAddr, Ipv4Addr, Ipv6Addr};
    use tower::ServiceExt;

    fn ipv4(a: u8, b: u8, c: u8, d: u8) -> IpAddr {
        IpAddr::V4(Ipv4Addr::new(a, b, c, d))
    }

    #[test]
    fn allows_loopback_and_cloudflare_ranges() {
        assert!(is_cloudflare_ip(ipv4(104, 16, 1, 1)));
        assert!(is_cloudflare_ip(ipv4(172, 64, 0, 1)));
        assert!(is_cloudflare_ip(IpAddr::V6(
            "2606:4700::1".parse::<Ipv6Addr>().unwrap()
        )));
        assert!(!is_cloudflare_ip(ipv4(192, 0, 2, 1)));
        assert!(!is_cloudflare_ip(ipv4(8, 8, 8, 8)));
    }

    #[test]
    fn requires_secret_when_configured() {
        let guard = OriginGuard::with_secret("s3cret");
        let cloudflare = ipv4(104, 16, 1, 1);
        assert!(guard.authorize(cloudflare, Some("s3cret")));
        assert!(!guard.authorize(cloudflare, Some("wrong")));
        assert!(!guard.authorize(cloudflare, None));
        assert!(!guard.authorize(ipv4(8, 8, 8, 8), Some("s3cret")));
    }

    #[test]
    fn without_secret_only_loopback_is_allowed() {
        let guard = OriginGuard::from_env();
        if guard.secret.is_none() {
            assert!(guard.authorize(ipv4(127, 0, 0, 1), None));
            assert!(!guard.authorize(ipv4(104, 16, 1, 1), None));
        }
    }

    #[tokio::test]
    async fn middleware_rejects_missing_secret_and_marks_responses_no_store() {
        let guard = Arc::new(OriginGuard::with_secret("s3cret"));
        let app = Router::new()
            .route("/mcp", get(|| async { "ok" }))
            .layer(middleware::from_fn_with_state(guard, guard_request));

        let denied = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/mcp")
                    .header("fly-client-ip", "104.16.1.1")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(denied.status(), StatusCode::FORBIDDEN);

        let wrong = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/mcp")
                    .header("fly-client-ip", "104.16.1.1")
                    .header(ORIGIN_SECRET_HEADER, "wrong")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(wrong.status(), StatusCode::FORBIDDEN);

        let allowed = app
            .oneshot(
                Request::builder()
                    .uri("/mcp")
                    .header("fly-client-ip", "104.16.1.1")
                    .header(ORIGIN_SECRET_HEADER, "s3cret")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(allowed.status(), StatusCode::OK);
        assert_eq!(
            allowed.headers().get(header::CACHE_CONTROL).unwrap(),
            "no-store"
        );
    }
}
