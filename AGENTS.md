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

`umcp` is an Elixir umbrella that will host the MCP servers and APIs that were
previously separate projects. The first planned port is `mcprs` (crates.io /
docs.rs MCP server) into `apps/rs`. Nothing has been ported yet.

- `apps/` — umbrella child applications (currently empty).
- `config/` — shared umbrella config.
- `vendor/clerk_elixir` — locally vendored Clerk Elixir SDK, patched in place.
- `../mcprs/` — the standalone Rust implementation being ported (reference
  only; it is no longer deployed).

## URL contract

All public endpoints follow one ordering and are served through the
`umcp.app` Cloudflare zone:

| Kind | Pattern | Example (`rs`) |
| ---- | ------- | -------------- |
| API  | `api.<mcp>.umcp.app` | `https://api.rs.umcp.app` |
| MCP  | `<mcp>.umcp.app/mcp` | `https://rs.umcp.app/mcp` |

- **Every API and every MCP endpoint must be protected.** Do not expose an
  unauthenticated API or MCP route. (Platform health checks, if needed, must
  stay minimal and leak nothing; `mcprs` used `/healthz` for Fly checks.)
- Hosted services keep the `mcprs` defence-in-depth pattern: the public MCP
  host (`<mcp>.umcp.app/mcp`) is a thin Cloudflare Worker proxy to
  `api.<mcp>.umcp.app`, and the origin rejects non-Cloudflare clients and
  requests without the shared origin secret. Edge auth is not a substitute for
  origin enforcement.
- The `mcprs` URLs (`rs.umcp.app/mcp`, `api.rs.umcp.app`) were taken down
  before this port started; do not assume they still exist until redeployed.

## Authentication: Clerk

We will use **Clerk** for OAuth into our MCP servers. When `mcprs` is ported to
`apps/rs`, add Clerk protection to it.

- `vendor/clerk_elixir` is sourced from
  `git@github.com:nathanjohnson320/clerk_elixir.git` at commit
  `7e2bf1a003bbddced8b4d8bff0e654e2423c254d` (tag `v2.0.0`), with `.git`
  removed. Treat it as our fork: patch it directly in `vendor/`, keep changes
  minimal and documented, and do not overwrite local patches from upstream
  without review.
- The vendor tree is old and is only a starting point. Known gaps to patch
  when wiring MCP OAuth:
  - it verifies Clerk session JWTs (`Clerk.Session.verify_and_validate/2`,
    `Clerk.AuthenticationPlug`) but has no OAuth 2.1 authorization-code/PKCE,
    dynamic client registration, or MCP OAuth helpers;
  - no RFC 9728 protected-resource metadata, no MCP `WWW-Authenticate`
    challenge responses, and no OAuth access-token `aud` validation;
  - `Clerk.HTTP` only matches a subset of HTTP statuses and has no network
    error handling; `Jason` is used without being a direct dependency;
  - dependencies are pinned from 2023–2024 (Finch 0.17, Joken 2.6, etc.) and
    need checking/upgrading for Elixir 1.20 / OTP 29.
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

Installed toolchain: Elixir 1.20.5, Erlang/OTP 29, Mix 1.20.5.

For Elixir child apps in this umbrella, follow the strict checks inherited from
`mcprs`:

```bash
mix format --check-formatted
mix compile --warnings-as-errors
mix test
```

Use Bun (not Node/npm) for any JavaScript/TypeScript tooling (for example
Cloudflare Workers).

## Conventions carried over from mcprs

- Fix root causes; prove changes with tests and the real artifact.
- Keep strict compiler/linter settings and formatting; do not weaken checks to
  make a change pass.
- No secrets in source or config; use environment variables.
- Keep deployment configuration per app and keep the Worker/origin split.
- Live upstream data is fetched per request where applicable; do not silently
  add caching that changes behavior.
