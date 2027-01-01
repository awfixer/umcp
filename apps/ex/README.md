# ex

`ex` is the Hex ecosystem sibling of `rs`: a Model Context Protocol (MCP)
server for [hex.pm](https://hex.pm) and [hexdocs.pm](https://hexdocs.pm), hosted
at `https://ex.umcp.app/mcp` behind Clerk OAuth.

## Features

- hex.pm package search, package metadata, published versions, dependencies,
  and documentation links/availability
- hexdocs.pm live documentation page content and package readmes
- all seven MCP tools:
  - `search_packages`
  - `get_package_info`
  - `get_package_versions`
  - `get_package_dependencies`
  - `get_package_documentation`
  - `get_package_readme`
  - `get_package_docs`
- MCP protocol support for the legacy `initialize` lifecycle (protocol versions
  `2024-11-05` through `2025-11-25`) and the per-request `2026-07-28` lifecycle
  (`server/discover`, `resultType` discriminators, caching hints, standard
  headers)
- structured JSON content plus MCP text content for every tool result
- stateless Streamable HTTP (`/mcp`, JSON responses) and stdio transports
- live upstream data on every tool call (no caching of hex.pm/hexdocs.pm data)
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
  secret (`x-ex-origin-secret`), with loopback allowed only for local
  development when no secret is set
- Fly.io + Cloudflare Worker deployment split

## Architecture

```
MCP client
  -> https://ex.umcp.app/mcp                     (Cloudflare Worker, worker/)
  -> https://api.ex.umcp.app/mcp                 (Elixir release on Fly.io, app umcp-ex)
  -> hex.pm / hexdocs.pm / Clerk JWKS            (fetched live on every call)
```

The Worker forwards `/mcp` and the OAuth metadata endpoints, injects
`x-ex-origin-secret`, strips client-supplied origin secret headers, and marks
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
| `EX_RESOURCE_URL` | Protected resource URL, default `https://ex.umcp.app/mcp` (also the expected token `aud`) |
| `EX_ORIGIN_SECRET` | Shared secret expected from the Worker |
| `EX_HTTP_PORT` / `PORT` | Start the HTTP listener on this port |
| `EX_HOST` | Bind address, default `127.0.0.1` (prod `0.0.0.0`) |
| `EX_ALLOWED_HOSTS` | Optional comma-separated Host header allowlist |
| `EX_REQUIRED_SCOPES` | Optional comma/space-separated scopes required on access tokens |
| `EX_SCOPES_SUPPORTED` | Scopes advertised in protected resource metadata, default `email profile` |
| `EX_REQUIRE_AUTH` | Set `true` to require tokens even on loopback when Clerk is unset |

When no Clerk domain is configured, loopback requests are allowed through for
local development; non-loopback requests are still rejected. Production
deployments configure Clerk and require a valid access token for every `/mcp`
request.

## Local development

```bash
mix deps.get

# Stdio transport
mix ex

# Streamable HTTP on http://127.0.0.1:3000/mcp
mix ex --http 3000 --host 127.0.0.1
```

For authenticated local testing, set `CLERK_DOMAIN` (or point at a Clerk test
instance) and send `Authorization: Bearer <access token>` with audience
`EX_RESOURCE_URL`.

## Tests and checks

From the umbrella root:

```bash
mix format --check-formatted
mix compile --warnings-as-errors
mix test
```

Worker (from `apps/ex/worker`):

```bash
bun install --frozen-lockfile
bun run typecheck
bun test
```

## Deployment

- `apps/ex/fly.toml` + `apps/ex/Dockerfile` build and run the release. Build
  context is the repository root:
  `flyctl deploy --config apps/ex/fly.toml --dockerfile apps/ex/Dockerfile --app umcp-ex`
- Fly secrets: `EX_ORIGIN_SECRET`, `CLERK_DOMAIN` (or `CLERK_PUBLISHABLE_KEY`),
  `CLERK_SECRET_KEY` (if needed), and optionally `CLERK_AUTHORIZED_PARTIES`,
  `EX_REQUIRED_SCOPES`.
- `apps/ex/worker/wrangler.toml` binds `ex.umcp.app` and sets
  `ORIGIN_URL=https://api.ex.umcp.app`. Set the Worker secret `ORIGIN_SECRET`
  to match `EX_ORIGIN_SECRET`.
- `apps/ex/scripts/live-smoke.mjs` verifies the unauthenticated `401`
  challenge, protected resource metadata, and origin lockdown; set
  `MCP_ACCESS_TOKEN` to also run authenticated tool calls.

Note: the `umcp.app` zone blocks cloud-hosted traffic at the edge, so live
smoke runs from cloud-hosted CI runners will be blocked unless run from an
allowed network or self-hosted runner.
