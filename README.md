# umcp

Elixir umbrella hosting MCP servers and APIs.

## Apps

- `apps/rs` — `rs`, the Elixir port of `mcprs`: an MCP server for crates.io and
  docs.rs at `https://rs.umcp.app/mcp` (API origin `https://api.rs.umcp.app`),
  protected with Clerk OAuth and the Cloudflare Worker/origin secret split.
- `apps/ex` — `ex`, the Hex ecosystem MCP server for hex.pm and hexdocs.pm at
  `https://ex.umcp.app/mcp` (API origin `https://api.ex.umcp.app`), using the
  same MCP protocol, Clerk OAuth protection, and Worker/origin split.
- `vendor/clerk_elixir` — locally vendored Clerk Elixir SDK, patched with
  upgraded dependencies, layered JWKS verification, OAuth 2.1/PKCE and dynamic
  client registration helpers, and MCP protected-resource helpers.
- `port/mcprs` — the standalone Rust implementation being ported (reference
  only).

## Development

Installed toolchain: Elixir 1.20.5, Erlang/OTP 29, Mix 1.20.5, Bun.

```bash
mix deps.get
mix format --check-formatted
mix compile --warnings-as-errors
mix test
```

Run a server locally:

```bash
mix rs                 # crates.io/docs.rs MCP over stdio
mix rs --http 3000     # Streamable HTTP on http://127.0.0.1:3000/mcp
mix ex                 # hex.pm/hexdocs.pm MCP over stdio
mix ex --http 3000     # Streamable HTTP on http://127.0.0.1:3000/mcp
```

See `AGENTS.md` for repository conventions and `apps/rs/README.md` /
`apps/ex/README.md` for each server's configuration, auth, and deployment
details.
