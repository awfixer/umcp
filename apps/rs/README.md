# rs

`rs` is the Elixir port of `mcprs`: a Model Context Protocol (MCP) server for
[crates.io](https://crates.io) and [docs.rs](https://docs.rs), living at
`https://rs.umcp.app/mcp` behind Clerk OAuth.

## Features

- crates.io search, crate metadata, published versions, dependencies, and readmes
- docs.rs documentation links, availability, live page content, and project links
- all seven MCP tools from `mcprs`:
  - `search_crates`
  - `get_crate_info`
  - `get_crate_versions`
  - `get_crate_dependencies`
  - `get_crate_documentation`
  - `get_crate_readme`
  - `get_crate_docs`
- MCP protocol support for the legacy `initialize` lifecycle (protocol versions
  `2024-11-05` through `2025-11-25`) and the per-request `2026-07-28` lifecycle
  (`server/discover`, `resultType` discriminators, caching hints, standard
  headers)
- structured JSON content plus MCP text content for every tool result
- stateless Streamable HTTP (`/mcp`, JSON responses) and stdio transports
- live upstream data on every tool call (no caching of crates.io/docs.rs data)
- Clerk OAuth 2.1 resource-server protection:
  - `401` with `WWW-Authenticate: Bearer resource_metadata="..."`
  - RFC 9728 protected resource metadata at
    `/.well-known/oauth-protected-resource` and
    `/.well-known/oauth-protected-resource/mcp`
  - RFC 8414 authorization server metadata relay at
    `/.well-known/oauth-authorization-server`
  - access-token JWT verification against Clerk JWKS with `iss`, `exp`, `nbf`,
    `aud` (resource URL), and optional required-scope validation
- origin guard: Cloudflare IP ranges (via `fly-client-ip`) + shared origin
  secret, with loopback allowed only for local development when no secret is set
- Fly.io + Cloudflare Worker deployment split

## Architecture

```
MCP client
  -> https://rs.umcp.app/mcp                     (Cloudflare Worker, worker/)
  -> https://api.rs.umcp.app/mcp                 (Elixir release on Fly.io, app umcp-rs)
  -> crates.io / docs.rs / Clerk JWKS            (fetched live on every call)
```

The Worker forwards `/mcp` and the OAuth metadata endpoints, injects
`x-rs-origin-secret`, strips client-supplied origin secret headers, and marks
all responses `cache-control: no-store`. The Fly origin rejects non-Cloudflare
clients and requests without the shared secret. `/healthz` is minimal and
unauthenticated for platform health checks.

## Configuration

Secrets come from the environment only.

| Variable | Purpose |
| -------- | ------- |
| `CLERK_DOMAIN` / `CLERK_ISSUER` / `CLERK_FRONTEND_API` / `CLERK_PUBLISHABLE_KEY` | Clerk instance domain/issuer used for JWKS and OAuth metadata (publishable key can be decoded to derive the Frontend API host) |
| `CLERK_SECRET_KEY` | Clerk Backend API secret key (optional for local JWT verification) |
| `CLERK_AUTHORIZED_PARTIES` | Optional comma-separated `azp` allowlist |
| `RS_RESOURCE_URL` | Protected resource URL, default `https://rs.umcp.app/mcp` (also the expected token `aud`) |
| `RS_ORIGIN_SECRET` (legacy `MCPRS_ORIGIN_SECRET`) | Shared secret expected from the Worker |
| `RS_HTTP_PORT` / `PORT` | Start the HTTP listener on this port |
| `RS_HOST` | Bind address, default `127.0.0.1` (prod `0.0.0.0`) |
| `RS_ALLOWED_HOSTS` | Optional comma-separated Host header allowlist |
| `RS_REQUIRED_SCOPES` | Optional comma/space-separated scopes required on access tokens |
| `RS_SCOPES_SUPPORTED` | Scopes advertised in protected resource metadata, default `email profile` |
| `RS_REQUIRE_AUTH` | Set `true` to require tokens even on loopback when Clerk is unset |

When no Clerk domain is configured, loopback requests are allowed through for
local development; non-loopback requests are still rejected. Production
deployments configure Clerk and require a valid access token for every `/mcp`
request.

## Local development

```bash
mix deps.get

# Stdio transport
mix rs

# Streamable HTTP on http://127.0.0.1:3000/mcp
mix rs --http 3000 --host 127.0.0.1
```

For authenticated local testing, set `CLERK_DOMAIN` (or point at a Clerk test
instance) and send `Authorization: Bearer <access token>` with audience
`RS_RESOURCE_URL`.

## Tests and checks

From the umbrella root:

```bash
mix format --check-formatted
mix compile --warnings-as-errors
mix test
```

Worker (from `apps/rs/worker`):

```bash
bun install --frozen-lockfile
bun run typecheck
bun test
```

## Deployment

- `apps/rs/fly.toml` + `apps/rs/Dockerfile` build and run the release. Build
  context is the repository root:
  `flyctl deploy --config apps/rs/fly.toml --dockerfile apps/rs/Dockerfile --app umcp-rs`
- Fly secrets: `RS_ORIGIN_SECRET`, `CLERK_DOMAIN` (or `CLERK_PUBLISHABLE_KEY`),
  `CLERK_SECRET_KEY` (if needed), and optionally `CLERK_AUTHORIZED_PARTIES`,
  `RS_REQUIRED_SCOPES`.
- `apps/rs/worker/wrangler.toml` binds `rs.umcp.app` and sets
  `ORIGIN_URL=https://api.rs.umcp.app`. Set the Worker secret `ORIGIN_SECRET`
  to match `RS_ORIGIN_SECRET`.
- `apps/rs/scripts/live-smoke.mjs` verifies the unauthenticated `401`
  challenge, protected resource metadata, and origin lockdown; set
  `MCP_ACCESS_TOKEN` to also run authenticated tool calls.

Note: the `umcp.app` zone blocks cloud-hosted traffic at the edge, so live
smoke runs from cloud-hosted CI runners will be blocked unless run from an
allowed network or self-hosted runner.
