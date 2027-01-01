# umcp agent guide

This file is the operating guide for agents working in this repository. It is
adapted from the `mcprs` project conventions (its deployment model, strict
checks, and hosted-service security posture) for the `umcp` umbrella.

## Keep this file current

Update this file whenever its data becomes outdated — dependencies, commands,
config, project structure, URLs, auth, or deployment. Stale data is worse than
no data: an outdated instruction actively misleads agents, so fix or remove it
in the same change that makes it stale.

## What this is

`umcp` is an Elixir umbrella that hosts MCP servers and APIs that were
previously separate projects. The first port is `mcprs` (crates.io / docs.rs MCP
server), now implemented in `apps/rs`:

- `apps/rs` — Elixir MCP server for crates.io and docs.rs. Implements all seven
  `mcprs` tools, MCP Streamable HTTP (`/mcp`, stateless JSON responses) and
  stdio transports, legacy `initialize` negotiation (`2024-11-05` through
  `2025-11-25`) plus `2026-07-28` (`server/discover`, `resultType`, caching
  hints), origin guard, Clerk OAuth protection, Worker proxy, Fly/Docker
  deployment, and live smoke script.
- `apps/ex` — Elixir MCP server for hex.pm and hexdocs.pm (`search_packages`,
  `get_package_info`, `get_package_versions`, `get_package_dependencies`,
  `get_package_documentation`, `get_package_readme`, `get_package_docs`), with
  the same protocol/auth/origin/Worker/deployment structure as `apps/rs`.
  Its Worker binds `ex.umcp.app` and proxies to `https://api.ex.umcp.app`.
- `apps/rs/worker` — Cloudflare Worker proxy binding `rs.umcp.app`, forwarding
  `/mcp`, `/.well-known/oauth-protected-resource`,
  `/.well-known/oauth-protected-resource/mcp`, and
  `/.well-known/oauth-authorization-server` to `https://api.rs.umcp.app` with
  `x-rs-origin-secret` injected.
- `config/` — shared umbrella config (`config/config.exs`,
  `config/runtime.exs`, per-env files).
- `vendor/clerk_elixir` — locally vendored Clerk Elixir SDK, patched in place.
- `port/mcprs` — the standalone Rust implementation being ported (reference
  only; it is no longer deployed).

## URL contract

All public endpoints follow one ordering and are served through the
`umcp.app` Cloudflare zone:

| Kind | Pattern | Examples |
| ---- | ------- | -------- |
| API  | `api.<mcp>.umcp.app` | `https://api.rs.umcp.app`, `https://api.ex.umcp.app` |
| MCP  | `<mcp>.umcp.app/mcp` | `https://rs.umcp.app/mcp`, `https://ex.umcp.app/mcp` |

- **Every API and every MCP endpoint must be protected.** Do not expose an
  unauthenticated API or MCP route. (Platform health checks, if needed, must
  stay minimal and leak nothing; `rs` serves `/healthz` with `ok` and
  `cache-control: no-store` for Fly checks.)
- Hosted services keep the `mcprs` defence-in-depth pattern: the public MCP
  host (`<mcp>.umcp.app/mcp`) is a thin Cloudflare Worker proxy to
  `api.<mcp>.umcp.app`, and the origin rejects non-Cloudflare clients and
  requests without the shared origin secret. Edge auth is not a substitute for
  origin enforcement.
  - Worker/origin secret headers: `x-rs-origin-secret` for `apps/rs` (legacy
    `x-mcprs-origin-secret` is also accepted by its origin) and
    `x-ex-origin-secret` for `apps/ex`.
  - Worker secret: `ORIGIN_SECRET`; origin envs: `RS_ORIGIN_SECRET` (legacy
    `MCPRS_ORIGIN_SECRET` fallback) and `EX_ORIGIN_SECRET`.
  - The `rs.*` / `ex.*` deployments must be redeployed before assuming the
    hosted endpoints exist; the old `mcprs` endpoints were taken down before
    the port started.

## Authentication: Clerk

`rs` uses **Clerk** as the OAuth 2.1 authorization server for MCP:

- On `/mcp`, missing or invalid tokens return `401` with
  `WWW-Authenticate: Bearer resource_metadata="https://<mcp>.umcp.app/.well-known/oauth-protected-resource/mcp"`
  (with `error="invalid_token"` / `error="insufficient_scope"` as appropriate).
- RFC 9728 protected resource metadata is served at
  `/.well-known/oauth-protected-resource` and
  `/.well-known/oauth-protected-resource/mcp`; it advertises the Clerk
  Frontend API issuer from `CLERK_DOMAIN` (or `CLERK_PUBLISHABLE_KEY`).
- Clerk's RFC 8414 metadata is relayed at
  `/.well-known/oauth-authorization-server` for older clients / DCR discovery.
- Access tokens are verified locally as JWTs against Clerk's JWKS
  (`/.well-known/jwks.json`) with `iss`, `exp`, `nbf`, `aud` (must match
  `RS_RESOURCE_URL` / `EX_RESOURCE_URL`, defaulting to
  `https://rs.umcp.app/mcp` and `https://ex.umcp.app/mcp`), and optional
  required scopes (`RS_REQUIRED_SCOPES` / `EX_REQUIRED_SCOPES`).
  `CLERK_SECRET_KEY` is only needed for Clerk Backend API calls, not local JWT
  verification.
- Local development: when no Clerk domain is configured, loopback requests are
  allowed through; non-loopback requests are still rejected. Set
  `RS_REQUIRE_AUTH=true` or `EX_REQUIRE_AUTH=true` to require tokens even on
  loopback.
- `vendor/clerk_elixir` is sourced from
  `git@github.com:nathanjohnson320/clerk_elixir.git` at commit
  `7e2bf1a003bbddced8b4d8bff0e654e2423c254d` (tag `v2.0.0`), with `.git`
  removed. Treat it as our fork: patch it directly in `vendor/`, keep changes
  minimal and documented, and do not overwrite local patches from upstream
  without review.
- Local patches already applied:
  - upgraded dependencies to Finch 0.25, Joken 2.8, JOSE 1.11, Plug 1.21,
    Jason 1.4, Multipart 0.6; dropped `joken_jwks`/old transitive stack;
  - replaced JokenJwks with a supervised JWKS cache (`Clerk.JWKS`,
    `Clerk.Session.FetchingStrategy`) that refreshes lazily and falls back to
    cached keys;
  - added `Clerk.Session.verify_and_validate/2` support for explicit issuer,
    `aud` validation (`:audience`/`:audiences`), required scopes, and static
    `:jwks` injection; fixed default `aud`/`azp`/`iss` handling;
  - added `Clerk.OAuth` (PKCE, authorization URL, code exchange, refresh,
    authorization-server metadata, dynamic client registration) and
    `Clerk.MCP` (RFC 9728 metadata, `WWW-Authenticate` challenges, bearer token
    extraction, audience-checked access-token verification);
  - fixed `Clerk.HTTP` status/network/JSON error handling and incorrect
    post/patch/put argument passing across resource modules;
  - added MCP OAuth helpers and tests.
- Secrets (`CLERK_SECRET_KEY`, origin secrets, etc.) come from runtime
  environment/secret stores only. Never commit them.

## Edge security: Cloudflare

The `umcp.app` zone has a WAF custom firewall rule (`http_request_firewall_custom`,
ruleset `db656544757545329dea26e8fad25ed0`) that blocks cloud-hosted traffic:

```
(ip.src in $cloud_hosted_ips or ip.geoip.asnum in {16509 14618})
```

- Action: `block`; applies to the whole zone (`*.umcp.app` and apex).
- `cloud_hosted_ips` is an account IP list of published Google Cloud ranges;
  AWS is blocked by ASN `16509` / `14618`.
- Requests from those networks will be blocked at the edge, including CI or
  cloud-hosted health checks. Do not add public health checks that need to
  bypass this without an explicit decision.
- Keep this rule and the list in place when adding new apps/subdomains.

## Toolchain and checks

Installed toolchain: Elixir 1.20.5, Erlang/OTP 29, Mix 1.20.5, Bun.

For Elixir child apps in this umbrella, follow the strict checks inherited from
`mcprs`:

```bash
mix format --check-formatted
mix compile --warnings-as-errors
mix test
```

Worker checks (`apps/rs/worker`):

```bash
bun install --frozen-lockfile
bun run typecheck
bun test
```

Use Bun (not Node/npm) for any JavaScript/TypeScript tooling (for example
Cloudflare Workers).

## Conventions carried over from mcprs

- Fix root causes; prove changes with tests and the real artifact.
- Keep strict compiler/linter settings and formatting; do not weaken checks to
  make a change pass.
- No secrets in source or config; use environment variables.
- Keep deployment configuration per app (`apps/<app>/Dockerfile`,
  `apps/<app>/fly.toml`, `apps/<app>/worker/`) and keep the Worker/origin split.
- Live upstream data is fetched per request where applicable; do not silently
  add caching that changes behavior.
