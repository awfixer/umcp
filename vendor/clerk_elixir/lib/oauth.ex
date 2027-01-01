defmodule Clerk.OAuth do
  @moduledoc """
  OAuth 2.1 helpers for Clerk acting as an authorization server for MCP.

  Includes PKCE helpers (RFC 7636), authorization URL construction, token
  exchange and refresh with the authorization-code flow, authorization server
  metadata lookup (RFC 8414), and dynamic client registration (RFC 7591).

  Clerk's Frontend API exposes OAuth endpoints under `https://<domain>`:

    * authorization: `/oauth/authorize`
    * token: `/oauth/token`
    * metadata: `/.well-known/oauth-authorization-server`
  """

  alias Clerk.Config
  alias Clerk.{HTTP, JWKS}

  @user_agent "clerk_elixir/2.0.0"
  @token_timeout 15_000

  @doc """
  Generates a PKCE verifier and S256 challenge.

  Returns a map with `:code_verifier`, `:code_challenge`, and
  `:code_challenge_method`.
  """
  @spec generate_pkce() :: %{
          code_verifier: String.t(),
          code_challenge: String.t(),
          code_challenge_method: String.t()
        }
  def generate_pkce do
    verifier = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    %{
      code_verifier: verifier,
      code_challenge: code_challenge(verifier, "S256"),
      code_challenge_method: "S256"
    }
  end

  @doc """
  Computes a PKCE code challenge for a verifier.
  """
  @spec code_challenge(String.t(), String.t()) :: String.t() | {:error, :unsupported_method}
  def code_challenge(verifier, method \\ "S256")

  def code_challenge(verifier, "S256") when is_binary(verifier) do
    Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)
  end

  def code_challenge(verifier, "plain") when is_binary(verifier), do: verifier
  def code_challenge(_verifier, _method), do: {:error, :unsupported_method}

  @doc """
  Verifies a PKCE verifier against a challenge in constant time.
  """
  @spec verify_pkce(String.t(), String.t(), String.t()) :: boolean()
  def verify_pkce(verifier, challenge, method \\ "S256")
      when is_binary(verifier) and is_binary(challenge) do
    case code_challenge(verifier, method) do
      computed when is_binary(computed) and byte_size(computed) == byte_size(challenge) ->
        Plug.Crypto.secure_compare(computed, challenge)

      _ ->
        false
    end
  end

  @doc """
  Builds a Clerk OAuth authorization URL for the authorization-code flow.

  Required params: `:client_id`, `:redirect_uri`.
  Optional params: `:scope`, `:state`, `:code_challenge`,
  `:code_challenge_method`, `:resource`, `:response_type`, `:prompt`,
  `:nonce`, and any additional params in `:extra`.
  """
  @spec authorization_url(Config.t() | String.t(), map() | keyword()) ::
          {:ok, String.t()} | {:error, term()}
  def authorization_url(config_or_domain, params) do
    params = Map.new(params)

    with {:ok, base} <- frontend_url(config_or_domain),
         {:ok, client_id} <- fetch_required(params, :client_id),
         {:ok, redirect_uri} <- fetch_required(params, :redirect_uri) do
      query =
        [
          {"response_type", Map.get(params, :response_type, "code")},
          {"client_id", client_id},
          {"redirect_uri", redirect_uri}
        ] ++
          optional_params(params, [
            :scope,
            :state,
            :code_challenge,
            :code_challenge_method,
            :resource,
            :prompt,
            :nonce
          ]) ++
          extra_params(Map.get(params, :extra))

      {:ok, "#{base}/oauth/authorize?#{URI.encode_query(query)}"}
    end
  end

  @doc """
  Exchanges an authorization code for tokens using PKCE.

  Required params: `:code`, `:redirect_uri`, `:client_id`, `:code_verifier`.
  Optional params: `:client_secret`.
  """
  @spec exchange_code(Config.t() | String.t(), map() | keyword()) ::
          {:ok, map()} | {:error, term()}
  def exchange_code(config_or_domain, params) do
    params = Map.new(params)

    with {:ok, code} <- fetch_required(params, :code),
         {:ok, redirect_uri} <- fetch_required(params, :redirect_uri),
         {:ok, client_id} <- fetch_required(params, :client_id),
         {:ok, code_verifier} <- fetch_required(params, :code_verifier) do
      form =
        [
          {"grant_type", "authorization_code"},
          {"code", code},
          {"redirect_uri", redirect_uri},
          {"client_id", client_id},
          {"code_verifier", code_verifier}
        ] ++ optional_params(params, [:client_secret, :resource])

      token_request(config_or_domain, form)
    end
  end

  @doc """
  Refreshes an access token.

  Required params: `:refresh_token`, `:client_id`.
  Optional params: `:client_secret`, `:scope`.
  """
  @spec refresh_token(Config.t() | String.t(), map() | keyword()) ::
          {:ok, map()} | {:error, term()}
  def refresh_token(config_or_domain, params) do
    params = Map.new(params)

    with {:ok, refresh_token} <- fetch_required(params, :refresh_token),
         {:ok, client_id} <- fetch_required(params, :client_id) do
      form =
        [
          {"grant_type", "refresh_token"},
          {"refresh_token", refresh_token},
          {"client_id", client_id}
        ] ++ optional_params(params, [:client_secret, :scope, :resource])

      token_request(config_or_domain, form)
    end
  end

  @doc """
  Fetches Clerk's OAuth authorization server metadata
  (`/.well-known/oauth-authorization-server`, RFC 8414).
  """
  @spec authorization_server_metadata(Config.t() | String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def authorization_server_metadata(config_or_domain, opts \\ []) do
    with {:ok, base} <- frontend_url(config_or_domain) do
      url = "#{base}/.well-known/oauth-authorization-server"
      http_get_json(url, config_opts(config_or_domain, opts))
    end
  end

  @doc """
  Registers an OAuth client dynamically (RFC 7591).

  The registration endpoint is taken from `:registration_endpoint`, or
  discovered from Clerk's authorization server metadata. `params` is the client
  metadata map (for example `%{client_name: "...", redirect_uris: [...]}`).
  """
  @spec register_client(Config.t() | String.t(), map() | keyword(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def register_client(config_or_domain, params, opts \\ []) do
    params = Map.new(params)
    http_opts = config_opts(config_or_domain, opts)

    with {:ok, endpoint} <- registration_endpoint(config_or_domain, opts) do
      request =
        Finch.build(
          :post,
          endpoint,
          [
            {"content-type", "application/json"},
            {"accept", "application/json"},
            {"user-agent", @user_agent}
          ],
          Jason.encode!(params)
        )

      request_json(request, http_opts)
    end
  end

  defp registration_endpoint(config_or_domain, opts) do
    case Keyword.get(opts, :registration_endpoint) do
      endpoint when is_binary(endpoint) and endpoint != "" ->
        {:ok, endpoint}

      _ ->
        with {:ok, metadata} <- authorization_server_metadata(config_or_domain, opts) do
          case metadata["registration_endpoint"] do
            endpoint when is_binary(endpoint) and endpoint != "" ->
              {:ok, endpoint}

            _ ->
              with {:ok, base} <- frontend_url(config_or_domain) do
                {:ok, "#{base}/oauth/register"}
              end
          end
        end
    end
  end

  defp token_request(config_or_domain, form) do
    with {:ok, base} <- frontend_url(config_or_domain) do
      request =
        Finch.build(
          :post,
          "#{base}/oauth/token",
          [
            {"content-type", "application/x-www-form-urlencoded"},
            {"accept", "application/json"},
            {"user-agent", @user_agent}
          ],
          URI.encode_query(form)
        )

      request_json(request, config_opts(config_or_domain, []))
    end
  end

  defp http_get_json(url, opts) do
    request =
      Finch.build(:get, url, [
        {"accept", "application/json"},
        {"user-agent", @user_agent}
      ])

    request_json(request, opts)
  end

  defp request_json(request, opts) do
    http_name = Keyword.get(opts, :http_name, ClerkHTTP)
    timeout = Keyword.get(opts, :receive_timeout, @token_timeout)

    try do
      case Finch.request(request, http_name, receive_timeout: timeout) do
        {:ok, %Finch.Response{status: status, body: body}} when status in 200..299 ->
          case Jason.decode(body) do
            {:ok, decoded} when is_map(decoded) -> {:ok, decoded}
            {:ok, other} -> {:ok, other}
            {:error, reason} -> {:error, {:decode_failed, reason}}
          end

        {:ok, %Finch.Response{status: status, body: body}} ->
          case Jason.decode(body) do
            {:ok, decoded} when is_map(decoded) -> {:error, decoded}
            _ -> {:error, {:http_error, status, to_string(body)}}
          end

        {:error, reason} ->
          {:error, {:request_failed, reason}}
      end
    rescue
      error -> {:error, {:request_failed, error}}
    catch
      :exit, reason -> {:error, {:request_failed, reason}}
    end
  end

  defp config_opts(%Config{} = config, opts) do
    opts
    |> Keyword.put(:config, config)
    |> Keyword.put_new(:http_name, config.http_name)
  end

  defp config_opts(config_or_domain, opts) when is_binary(config_or_domain) do
    Keyword.put_new(opts, :http_name, ClerkHTTP)
  end

  defp frontend_url(%Config{} = config), do: frontend_url(config.domain)

  defp frontend_url(domain) when is_binary(domain) do
    case String.trim(domain) do
      "" -> {:error, :missing_domain}
      value -> {:ok, Config.frontend_api_url_from_domain(value)}
    end
  end

  defp frontend_url(_), do: {:error, :missing_domain}

  defp fetch_required(params, key) do
    case Map.get(params, key) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> {:error, {:missing_param, key}}
    end
  end

  defp optional_params(params, keys) do
    Enum.flat_map(keys, fn key ->
      case Map.get(params, key) do
        nil -> []
        "" -> []
        value when is_binary(value) -> [{Atom.to_string(key), value}]
        value -> [{Atom.to_string(key), to_string(value)}]
      end
    end)
  end

  defp extra_params(nil), do: []

  defp extra_params(extra) when is_map(extra) or is_list(extra) do
    Enum.map(extra, fn
      {key, value} when is_atom(key) -> {Atom.to_string(key), to_string(value)}
      {key, value} when is_binary(key) -> {key, to_string(value)}
    end)
  end

  defp extra_params(_), do: []

  @doc false
  def fetch_jwks(config_or_domain, opts \\ []) do
    with {:ok, base} <- frontend_url(config_or_domain) do
      JWKS.fetch("#{base}/.well-known/jwks.json",
        http_name: Keyword.get(opts, :http_name, ClerkHTTP),
        receive_timeout: Keyword.get(opts, :receive_timeout, 5_000)
      )
    end
  end

  @doc false
  def encode_form(params), do: HTTP.encode_query(Map.new(params))
end
