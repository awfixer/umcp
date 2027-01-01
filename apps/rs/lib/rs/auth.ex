defmodule Rs.Auth do
  @moduledoc """
  Clerk-backed OAuth protection for the MCP endpoint.

  The server acts as an OAuth 2.1 protected resource (RFC 9728):

    * unauthenticated requests receive `401` with a `WWW-Authenticate: Bearer`
      challenge pointing at the protected resource metadata;
    * access tokens are verified as Clerk JWTs with `iss`, `aud`, and `exp`
      validation plus optional required scopes;
    * the protected resource metadata advertises Clerk as the authorization
      server.

  When no Clerk domain is configured in development/test, loopback requests are
  allowed through so the server can be exercised locally without credentials.
  Non-loopback requests are still rejected. Set `require_auth: true` (or
  `RS_REQUIRE_AUTH=true`) to require tokens even on loopback.
  """

  alias Clerk.{Config, MCP}
  alias Rs.Origin

  @default_resource_url "https://rs.umcp.app/mcp"

  defstruct [
    :domain,
    :issuer,
    :secret_key,
    :authorized_parties,
    :audience,
    :resource_url,
    :metadata_url,
    :scopes_supported,
    :required_scopes,
    :jwks_url,
    :jwks,
    :verifier,
    :clerk_http_name,
    require_auth: false
  ]

  @type t :: %__MODULE__{}

  @doc """
  Loads authentication configuration from application config, with optional
  per-call overrides.
  """
  @spec load(keyword() | map()) :: t()
  def load(overrides \\ []) do
    overrides = Map.new(overrides)
    clerk = Map.get(overrides, :clerk, Application.get_env(:rs, :clerk))
    resource_url = Map.get(overrides, :resource_url) || Application.get_env(:rs, :resource_url) || @default_resource_url

    scopes_supported =
      Map.get(overrides, :scopes_supported) ||
        Application.get_env(:rs, :scopes_supported) ||
        ["email", "profile"]

    required_scopes =
      Map.get(overrides, :required_scopes) ||
        Application.get_env(:rs, :required_scopes) ||
        []

    require_auth =
      Map.get(overrides, :require_auth) ||
        Application.get_env(:rs, :require_auth) ||
        env_truthy?("RS_REQUIRE_AUTH")

    base = %__MODULE__{
      resource_url: resource_url,
      metadata_url: MCP.resource_metadata_url(resource_url),
      scopes_supported: scopes_supported,
      required_scopes: required_scopes,
      require_auth: require_auth
    }

    clerk_map = normalize_clerk(clerk, overrides)

    case clerk_map do
      %{domain: domain} = map when is_binary(domain) and domain != "" ->
        issuer = Map.get(map, :issuer) || Config.frontend_api_url_from_domain(domain)

        %{
          base
          | domain: domain,
            issuer: issuer,
            secret_key: Map.get(map, :secret_key),
            authorized_parties: Map.get(map, :authorized_parties),
            audience: Map.get(map, :audience) || resource_url,
            jwks_url: Map.get(map, :jwks_url),
            jwks: Map.get(map, :jwks),
            verifier: Map.get(map, :verifier),
            clerk_http_name: Map.get(map, :http_name)
        }

      _ ->
        %{
          base
          | domain: nil,
            issuer: nil,
            audience: nil,
            jwks_url: Map.get(overrides, :jwks_url),
            jwks: Map.get(overrides, :jwks),
            verifier: Map.get(overrides, :verifier)
        }
    end
  end

  @doc """
  Returns true when Clerk authentication is configured.
  """
  @spec configured?(t()) :: boolean()
  def configured?(%__MODULE__{domain: domain}), do: is_binary(domain) and domain != ""

  @doc """
  Builds RFC 9728 protected resource metadata for this server.
  """
  @spec protected_resource_metadata(t()) :: map()
  def protected_resource_metadata(%__MODULE__{} = config) do
    MCP.protected_resource_metadata(config.resource_url,
      issuer: config.issuer,
      scopes_supported: config.scopes_supported
    )
  end

  @doc """
  Builds the `WWW-Authenticate` challenge value for this server.
  """
  @spec www_authenticate(t(), keyword() | map()) :: String.t()
  def www_authenticate(%__MODULE__{} = config, opts \\ []) do
    MCP.www_authenticate(config.metadata_url, opts)
  end

  @doc """
  Authenticates a Plug connection.

  Returns `{:ok, claims}` or an error tuple describing why authentication
  failed.
  """
  @spec authenticate(Plug.Conn.t(), t()) :: {:ok, map()} | {:error, term()}
  def authenticate(conn, %__MODULE__{} = config) do
    if config.verifier != nil do
      authenticate_with_verifier(conn, config)
    else
      authenticate_with_clerk(conn, config)
    end
  end

  defp authenticate_with_verifier(conn, config) do
    case bearer_from_conn(conn) do
      {:ok, token} ->
        call_verifier(config.verifier, token, config)

      {:error, reason} ->
        if local_bypass_allowed?(conn, config) do
          {:ok, %{"sub" => "local-dev", "auth" => "local"}}
        else
          {:error, reason}
        end
    end
  end

  defp authenticate_with_clerk(conn, %__MODULE__{domain: nil} = config) do
    if local_bypass_allowed?(conn, config) do
      {:ok, %{"sub" => "local-dev", "auth" => "local"}}
    else
      {:error, :not_configured}
    end
  end

  defp authenticate_with_clerk(conn, %__MODULE__{} = config) do
    with {:ok, token} <- bearer_from_conn(conn) do
      clerk_config = %Config{
        domain: config.domain,
        secret_key: config.secret_key,
        authorized_parties: config.authorized_parties,
        issuer: config.issuer,
        audience: config.audience,
        http_name: config.clerk_http_name || Rs.Finch,
        fetching_strategy: Clerk.Session.FetchingStrategy
      }

      verify_opts =
        [
          config: clerk_config,
          audience: config.audience,
          required_scopes: config.required_scopes,
          require_audience: config.audience != nil
        ]
        |> maybe_put(:jwks, config.jwks)
        |> maybe_put(:jwks_url, config.jwks_url)

      case MCP.verify_access_token(token, verify_opts) do
        {:ok, claims} ->
          {:ok, claims}

        {:error, {:insufficient_scope, missing}} ->
          {:error, {:insufficient_scope, missing}}

        {:error, :invalid_audience} ->
          {:error, :invalid_token}

        {:error, _reason} ->
          {:error, :invalid_token}
      end
    end
  end

  defp call_verifier(verifier, token, config) when is_function(verifier, 2) do
    case verifier.(token, config) do
      {:ok, claims} when is_map(claims) -> {:ok, claims}
      {:error, reason} -> {:error, reason}
      _ -> {:error, :invalid_token}
    end
  end

  defp call_verifier(verifier, token, _config) when is_function(verifier, 1) do
    case verifier.(token) do
      {:ok, claims} when is_map(claims) -> {:ok, claims}
      {:error, reason} -> {:error, reason}
      _ -> {:error, :invalid_token}
    end
  end

  defp call_verifier(_verifier, _token, _config), do: {:error, :invalid_token}

  defp local_bypass_allowed?(conn, config) do
    if config.require_auth do
      false
    else
      client_ip = request_ip(conn)
      Origin.is_loopback_ip?(client_ip)
    end
  end

  defp bearer_from_conn(conn) do
    case Plug.Conn.get_req_header(conn, "authorization") do
      [] ->
        {:error, :missing_token}

      values ->
        case MCP.bearer_token(values) do
          {:ok, token} -> {:ok, token}
          :error -> {:error, :malformed_token}
        end
    end
  end

  @doc """
  Extract the client IP exactly like the origin guard does.
  """
  @spec request_ip(Plug.Conn.t()) :: Origin.ip() | nil
  def request_ip(conn) do
    fly_ip =
      case Plug.Conn.get_req_header(conn, Origin.client_ip_header()) do
        [value | _] -> value
        [] -> nil
      end

    Origin.request_client_ip(fly_ip, conn.remote_ip)
  end

  defp normalize_clerk(nil, overrides) do
    if Map.get(overrides, :domain) do
      overrides
    else
      nil
    end
  end

  @clerk_keys [
    :domain,
    :issuer,
    :secret_key,
    :authorized_parties,
    :audience,
    :jwks_url,
    :jwks,
    :verifier,
    :http_name
  ]

  defp normalize_clerk(clerk, overrides) when is_list(clerk) do
    clerk |> Map.new() |> normalize_clerk(overrides)
  end

  defp normalize_clerk(clerk, overrides) when is_map(clerk) do
    normalized =
      Map.new(clerk, fn {key, value} ->
        key = if is_binary(key), do: String.to_atom(key), else: key
        {key, value}
      end)

    normalized
    |> Map.merge(Map.take(overrides, @clerk_keys))
    |> normalize_domain()
  end

  defp normalize_clerk(_other, overrides), do: normalize_clerk(nil, overrides)

  defp normalize_domain(%{domain: domain} = map) when is_binary(domain) do
    normalized =
      domain
      |> String.trim()
      |> String.trim_trailing("/")
      |> String.replace_prefix("https://", "")
      |> String.replace_prefix("http://", "")

    %{map | domain: normalized}
  end

  defp normalize_domain(map), do: map

  defp maybe_put(opts, _key, nil), do: opts
  defp maybe_put(opts, key, value), do: Keyword.put(opts, key, value)

  defp env_truthy?(name) do
    case System.get_env(name) do
      value when is_binary(value) ->
        String.downcase(String.trim(value)) in ["1", "true", "yes", "on"]

      _ ->
        false
    end
  end
end
