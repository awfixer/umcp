defmodule Clerk.MCP do
  @moduledoc """
  MCP OAuth helpers for Clerk-backed protected resources.

  Implements the resource-server side of the MCP authorization specification:

    * RFC 9728 protected resource metadata documents
    * `WWW-Authenticate: Bearer` challenges pointing to that metadata
    * Bearer token extraction and OAuth access-token verification with `aud`
      (audience) validation
  """

  alias Clerk.{Config, Session}

  @resource_metadata_path "/.well-known/oauth-protected-resource"

  @doc """
  Builds the RFC 9728 protected resource metadata URL for an MCP resource URL.

  RFC 9728 section 3 inserts `/.well-known/oauth-protected-resource` between
  the host and the path:

      iex> Clerk.MCP.resource_metadata_url("https://rs.umcp.app/mcp")
      "https://rs.umcp.app/.well-known/oauth-protected-resource/mcp"

      iex> Clerk.MCP.resource_metadata_url("https://rs.umcp.app")
      "https://rs.umcp.app/.well-known/oauth-protected-resource"
  """
  @spec resource_metadata_url(String.t()) :: String.t()
  def resource_metadata_url(resource_url) when is_binary(resource_url) do
    uri = URI.parse(resource_url)
    path = uri.path || ""
    normalized_path = String.trim_trailing(path, "/")

    metadata_path =
      case normalized_path do
        "" -> @resource_metadata_path
        "/" -> @resource_metadata_path
        other -> @resource_metadata_path <> other
      end

    URI.to_string(%{uri | path: metadata_path, query: uri.query, fragment: nil})
  end

  @doc """
  Generates RFC 9728 protected resource metadata for the given resource URL.

  Options:

    * `:issuer` - Clerk Frontend API origin (authorization server identifier).
    * `:config` - `%Clerk.Config{}` used to derive the issuer.
    * `:scopes_supported` - list of scopes the resource accepts.
    * `:bearer_methods_supported` - defaults to `["header"]`.
    * `:resource_name`, `:resource_documentation`, `:resource_policy_uri` -
      optional human-readable metadata.
    * `:properties` - additional map merged into the result. `resource` cannot
      be overridden.
  """
  @spec protected_resource_metadata(String.t(), keyword() | map()) :: map()
  def protected_resource_metadata(resource_url, opts \\ [])

  def protected_resource_metadata(resource_url, %Config{} = config) do
    protected_resource_metadata(resource_url, config: config)
  end

  def protected_resource_metadata(resource_url, opts) when is_map(opts) and not is_struct(opts) do
    protected_resource_metadata(resource_url, Map.to_list(opts))
  end

  def protected_resource_metadata(resource_url, opts) when is_list(opts) do
    issuer =
      Keyword.get(opts, :issuer) ||
        case Keyword.get(opts, :config) do
          %Config{} = config -> Config.issuer(config)
          _ -> nil
        end

    base = %{
      "resource" => resource_url,
      "authorization_servers" => if(is_binary(issuer) and issuer != "", do: [issuer], else: []),
      "bearer_methods_supported" => Keyword.get(opts, :bearer_methods_supported, ["header"])
    }

    base =
      case Keyword.get(opts, :scopes_supported) do
        scopes when is_list(scopes) and scopes != [] ->
          Map.put(base, "scopes_supported", scopes)

        _ ->
          base
      end

    base =
      Enum.reduce(
        [:resource_name, :resource_documentation, :resource_policy_uri],
        base,
        fn key, acc ->
          case Keyword.get(opts, key) do
            value when is_binary(value) and value != "" ->
              Map.put(acc, Atom.to_string(key), value)

            _ ->
              acc
          end
        end
      )

    case Keyword.get(opts, :properties) do
      extra when is_map(extra) -> Map.merge(base, Map.delete(extra, "resource"))
      _ -> base
    end
  end

  @doc """
  Builds a `WWW-Authenticate` header value for a Bearer challenge.

  Options:

    * `:error` - OAuth error code such as `"invalid_token"` or
      `"insufficient_scope"`.
    * `:error_description` - human-readable description.
    * `:scope` - space-delimited required scope.
    * `:realm` - optional realm.
  """
  @spec www_authenticate(String.t(), keyword() | map()) :: String.t()
  def www_authenticate(resource_metadata_url, opts \\ []) do
    opts = Map.new(opts)

    auth_params =
      [
        optional_quoted("error", Map.get(opts, :error)),
        optional_quoted("error_description", Map.get(opts, :error_description)),
        optional_quoted("scope", Map.get(opts, :scope)),
        optional_quoted("realm", Map.get(opts, :realm)),
        {"resource_metadata", quote_value(resource_metadata_url)}
      ]
      |> Enum.reject(&is_nil/1)

    "Bearer " <> Enum.map_join(auth_params, ", ", fn {key, value} -> "#{key}=#{value}" end)
  end

  @doc """
  Extracts a Bearer token from an `Authorization` header value.
  """
  @spec bearer_token(String.t() | [String.t()] | nil) :: {:ok, String.t()} | :error
  def bearer_token(header) when is_list(header) do
    case header do
      [value | _] -> bearer_token(value)
      [] -> :error
    end
  end

  def bearer_token(header) when is_binary(header) do
    case String.split(String.trim(header), ~r/\s+/, parts: 2) do
      [scheme, token] ->
        if String.downcase(scheme) == "bearer", do: validate_token(token), else: :error

      _ ->
        :error
    end
  end

  def bearer_token(_), do: :error

  defp validate_token(token) do
    token = String.trim(token)

    if token == "" or String.contains?(token, [" ", "\t", "\n", "\r"]) do
      :error
    else
      {:ok, token}
    end
  end

  @doc """
  Verifies a Clerk OAuth access token for this resource.

  This delegates to `Clerk.Session.verify_and_validate/2` and enforces an
  audience when one is supplied through `:audience`, `:audiences`, or the
  config's `:audience`.
  """
  @spec verify_access_token(String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def verify_access_token(token, opts \\ []) when is_binary(token) do
    config = Keyword.get(opts, :config)

    audience =
      Keyword.get(opts, :audience) ||
        Keyword.get(opts, :audiences) ||
        case config do
          %Config{audience: audience} -> audience
          _ -> nil
        end

    opts =
      cond do
        audience != nil -> Keyword.put(opts, :audience, audience)
        Keyword.get(opts, :require_audience, false) -> opts
        true -> opts
      end

    if Keyword.get(opts, :require_audience, false) and audience in [nil, [], ""] do
      {:error, :missing_audience}
    else
      Session.verify_and_validate(token, opts)
    end
  end

  defp optional_quoted(_key, nil), do: nil
  defp optional_quoted(_key, ""), do: nil
  defp optional_quoted(key, value), do: {key, quote_value(value)}

  defp quote_value(value) do
    escaped =
      value
      |> to_string()
      |> String.replace("\\", "\\\\")
      |> String.replace("\"", "\\\"")

    "\"#{escaped}\""
  end
end
