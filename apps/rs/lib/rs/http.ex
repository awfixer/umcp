defmodule Rs.HTTP do
  @moduledoc """
  Starts the Bandit HTTP server for the MCP router.

  Used by the CLI (`rs --http [PORT] [--host ADDR]`) and tests. In production
  the application supervisor starts Bandit directly when `RS_HTTP_PORT` (or
  `PORT`) is set.
  """

  alias Rs.Application

  @doc """
  Starts the HTTP listener and returns `{:ok, pid}`.
  """
  @spec start_link(keyword()) :: GenServer.on_start() | {:error, term()}
  def start_link(opts \\ []) do
    port = Keyword.get(opts, :port, 3000)
    host = Keyword.get(opts, :host, "127.0.0.1")
    router_opts = Keyword.get(opts, :router_opts, [])

    Bandit.start_link(
      plug: {Rs.Router, router_opts},
      scheme: :http,
      port: port,
      ip: Application.parse_host(host)
    )
  end

  @doc """
  Returns the TCP port the listener is bound to, if available.
  """
  @spec port(pid()) :: pos_integer() | nil
  def port(pid) when is_pid(pid) do
    case ThousandIsland.listener_info(pid) do
      {:ok, {_ip, port}} when is_integer(port) -> port
      _ -> nil
    end
  catch
    _, _ -> nil
  end
end
