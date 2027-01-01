# mcprs

A Model Context Protocol (MCP) server for [crates.io](https://crates.io) and [docs.rs](https://docs.rs).

`mcprs` merges the capabilities of the two earlier prototype servers:

- crates.io search, crate metadata, published versions, dependencies, and readmes
- docs.rs documentation links, availability, live page content, and project links
- modern MCP support with rmcp 3 and the MCP `2026-07-28` protocol
- stdio and stateless Streamable HTTP (`/mcp`) transports
- strict Rust lints, formatting, and test configuration
- hosted deployment at `https://rs.umcp.app/mcp` through a Cloudflare Worker
  proxy in front of a Fly.io-hosted Rust container

## Hosted deployment

```
MCP client
  -> https://rs.umcp.app/mcp       (Cloudflare Worker, worker/)
  -> https://api.rs.umcp.app/mcp   (Rust container on Fly.io, app mcprs)
  -> crates.io / docs.rs           (fetched live on every tool call)
```

The Worker is a thin live proxy: it adds the shared
`x-mcprs-origin-secret` header and forwards the response without caching.
The Fly.io origin accepts `/mcp` only from Cloudflare's published IP ranges
(via the `Fly-Client-IP` header) and only with the matching shared secret,
so direct requests to `api.rs.umcp.app` or `mcprs.fly.dev` return `403`.
`/healthz` is unauthenticated for Fly health checks.

## Tools

- `search_crates` — search crates.io by name or keyword
- `get_crate_info` — get crate metadata, latest version, license, links, and downloads
- `get_crate_versions` — list published versions with dates, downloads, yank status, and features
- `get_crate_dependencies` — list dependencies for a version (latest stable by default)
- `get_crate_documentation` — get docs.rs documentation links and availability plus project links
- `get_crate_readme` — get a crate version readme as plain text from crates.io
- `get_crate_docs` — fetch a docs.rs documentation page live as plain text

All tools return structured JSON content alongside the MCP text content, and
all upstream data (including readmes and docs.rs pages) is fetched live per
call rather than cached or bundled.

## Installation

### Cargo

```bash
cargo install --path .
```

### Nix

The flake pins Rust 1.101.0 (the latest stable release as of 2026-12-31) through
`rust-overlay`.

```bash
nix build
nix develop
```

## Running

### Stdio (default)

```bash
mcprs
```

### Streamable HTTP

```bash
mcprs --http
# listens on http://127.0.0.1:3000/mcp

mcprs --http 8080 --host 127.0.0.1
```

The HTTP transport runs in stateless mode for the MCP `2026-07-28` protocol and
prefers JSON responses for simple tool calls. Use `/mcp` as the endpoint URL.
For public deployments, configure your reverse proxy and host/origin validation
appropriately.

In HTTP mode the origin guard allows loopback requests (for local development)
and requests from Cloudflare IP ranges that present the shared secret from
`MCPRS_ORIGIN_SECRET`. When that variable is unset, non-loopback requests are
rejected. Set `MCPRS_ORIGIN_SECRET` to the same value configured as the Worker's
`ORIGIN_SECRET` secret in production.

### MCP client configuration

Stdio:

```json
{
  "mcpServers": {
    "mcprs": {
      "command": "/path/to/mcprs"
    }
  }
}
```

Streamable HTTP (hosted):

```json
{
  "mcpServers": {
    "mcprs": {
      "url": "https://rs.umcp.app/mcp"
    }
  }
}
```

Local Streamable HTTP:

```json
{
  "mcpServers": {
    "mcprs": {
      "url": "http://127.0.0.1:3000/mcp"
    }
  }
}
```

## Toolchain

The repository pins the latest stable Rust toolchain as of 2026-12-31:

- Rust `1.101.0` in [`.rust-toolchain`](.rust-toolchain)
- The same version in [`flake.nix`](flake.nix)
- `rust-version = "1.101"` in `Cargo.toml`

## Worker development

The Cloudflare Worker lives in [`worker/`](worker/) and proxies
`https://rs.umcp.app/mcp` to the Fly.io app. It uses Bun for scripts and tests:

```bash
cd worker
bun install --frozen-lockfile
bun run typecheck
bun test
```

`wrangler.toml` binds the `rs.umcp.app` custom domain and sets `ORIGIN_URL` to
`https://api.rs.umcp.app`. The Worker needs an `ORIGIN_SECRET` secret set with
`wrangler secret put ORIGIN_SECRET`, matching `MCPRS_ORIGIN_SECRET` on the Fly
app. Set `workers_dev = false`, so the Worker is only served on its custom
domain.

## CI and deployment

GitHub Actions workflows:

- `.github/workflows/ci.yml` — Rust fmt, clippy, tests, docs, and `cargo audit`,
  plus Worker typecheck and tests.
- `.github/workflows/deploy.yml` — on pushes to `master`, deploys the Fly.io
  app (`FLY_API_TOKEN` secret) and then the Worker (`CLOUDFLARE_API_TOKEN` and
  `CLOUDFLARE_ACCOUNT_ID` secrets), followed by a live smoke test.
- `.github/workflows/live.yml` — hourly live smoke test of
  `https://rs.umcp.app/mcp`. It verifies MCP initialize/tools, compares
  `get_crate_info("serde")` against the live crates.io API, fetches live
  docs.rs content through `get_crate_docs`, and confirms that direct requests
  to `api.rs.umcp.app` and `mcprs.fly.dev` are rejected with `403`.
- Dependabot keeps Cargo, Bun, Docker, and GitHub Actions dependencies updated.

`scripts/live-smoke.mjs` can also be run locally with `node`.

## Development and strict checks

The workspace enables deny-level `rustc` lints plus Clippy `all`, `pedantic`,
`nursery`, `cargo`, and a broad set of restriction lints. See `Cargo.toml`,
`clippy.toml`, `rustfmt.toml`, `.cargo/config.toml`, and `.config/nextest.toml`.

```bash
cargo fmt --all -- --check
cargo check --workspace --all-targets --all-features --locked
cargo clippy --workspace --all-targets --all-features --locked -- -D warnings
cargo test --workspace --all-targets --all-features --locked
RUSTDOCFLAGS="-D warnings" cargo doc --workspace --all-features --no-deps --locked
```

## License

MIT
