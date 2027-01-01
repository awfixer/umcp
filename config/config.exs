import Config

# Keep logs off stdout so the stdio MCP transport stays clean JSON-RPC.
config :logger, :default_handler, config: [type: :standard_error]

import_config "#{config_env()}.exs"
