import Config

config :logger, level: :info

# HTTP starts automatically when RS_HTTP_PORT / EX_HTTP_PORT (or PORT) is set at
# runtime. Keep secrets out of build-time config.
config :rs,
  start_http: false,
  allowed_hosts: ["localhost", "127.0.0.1", "::1", "api.rs.umcp.app", "rs.umcp.app"]

config :ex,
  start_http: false,
  allowed_hosts: ["localhost", "127.0.0.1", "::1", "api.ex.umcp.app", "ex.umcp.app"]
