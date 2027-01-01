defmodule Ex.Clerk.FetchingStrategy do
  @moduledoc """
  JWKS cache strategy for the `ex` MCP server's Clerk instance.

  The strategy is started by `Ex.Application` under its own process name so the
  `rs` and `ex` applications can coexist in one umbrella node.
  """

  use Clerk.Session.FetchingStrategy
end
