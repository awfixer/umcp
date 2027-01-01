defmodule Ex.Application do
  @moduledoc false

  use Application

  alias Ex.Clerk.FetchingStrategy
  alias Ex.Auth

  @impl true
  def start(_type, _args) do
    children =
      [
        {Finch, name: Ex.Finch}
      ] ++
        jwks_children() ++
        http_children()

    Supervisor.start_link(children, strategy: :one_for_one, name: Ex.Supervisor)
  end

  defp jwks_children do
    auth = Auth.load()

    if Auth.configured?(auth) do
      jwks_url =
        auth.jwks_url || "#{Clerk.Config.frontend_api_url(%Clerk.Config{domain: auth.domain})}/.well-known/jwks.json"

      [
        {FetchingStrategy,
         name: FetchingStrategy,
         jwks_url: jwks_url,
         http_name: Ex.Finch,
         first_fetch_sync: false}
      ]
    else
      []
    end
  end

  defp http_children do
    if Application.get_env(:ex, :start_http, false) do
      port = Application.get_env(:ex, :http_port) || 3000
      host = Application.get_env(:ex, :http_host) || "127.0.0.1"

      [
        {Bandit,
         plug: {Ex.Router, []},
         scheme: :http,
         port: port,
         ip: parse_host(host)}
      ]
    else
      []
    end
  end

  @doc false
  def parse_host(host) when is_tuple(host), do: host

  def parse_host(host) when is_binary(host) do
    case :inet.parse_address(String.to_charlist(host)) do
      {:ok, ip} ->
        ip

      {:error, _} ->
        case host do
          "localhost" -> {127, 0, 0, 1}
          _ -> {0, 0, 0, 0}
        end
    end
  end
end
