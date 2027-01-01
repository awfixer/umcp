import Config

# Test configuration is intentionally explicit: no HTTP listener starts
# automatically, no external network calls are required, and host validation is
# relaxed so Plug.Test connections with the default host work.
config :rs,
  start_http: false,
  allowed_hosts: nil,
  clerk: nil,
  registry_client: nil,
  origin_secret: nil,
  resource_url: "https://rs.umcp.app/mcp"

config :ex,
  start_http: false,
  allowed_hosts: nil,
  clerk: nil,
  registry_client: nil,
  origin_secret: nil,
  resource_url: "https://ex.umcp.app/mcp"
