defmodule Clerk.Session do
  @moduledoc """
  Session handles JWT validation and decoding.

  ## Usage

  ```elixir
    Clerk.Session.verify_and_validate!(jwt)
    %{
      "azp" => "https://example.accounts.dev",
      "exp" => 1706308195,
      "iat" => 1706308135,
      "iss" => "https://example.clerk.accounts.dev",
      "nbf" => 1706308125,
      "sid" => "sess_2bVftP1rQemOu4CPj9999999999",
      "sub" => "user_2bVftRtFezPdchfaz9999999999"
    }
  ```

  When running multiple Clerk tenants, pass the same `%Clerk.Config{}` used to
  start the supervisor:

  ```elixir
    Clerk.Session.verify_and_validate(jwt, config: config)
  ```

  OAuth access tokens can additionally be checked against an expected audience
  (the protected resource URL) and required scopes:

  ```elixir
    Clerk.Session.verify_and_validate(token,
      config: config,
      audience: "https://rs.umcp.app/mcp",
      required_scopes: ["profile"]
    )
  ```
  """
  import Joken.Config, only: [default_claims: 1, add_claim: 4]

  alias Clerk.Config
  alias Clerk.Session.FetchingStrategy

  @allowed_algorithms [
    "RS256",
    "RS384",
    "RS512",
    "PS256",
    "PS384",
    "PS512",
    "ES256",
    "ES384",
    "ES512"
  ]
  @default_leeway_seconds 0

  def token_config do
    token_config_for(Config.default())
  end

  def token_config_for(%Config{} = config) do
    token_config_for(config, [])
  end

  def token_config_for(%Config{} = config, opts) do
    authorized_parties = Keyword.get(opts, :authorized_parties, config.authorized_parties)
    issuer = Keyword.get(opts, :issuer) || Config.issuer(config)

    token_config =
      [skip: [:iss, :aud], leeway: Keyword.get(opts, :leeway, @default_leeway_seconds)]
      |> default_claims()
      |> add_claim(
        "iss",
        fn -> issuer end,
        &(&1 == issuer)
      )

    if is_list(authorized_parties) and authorized_parties != [] do
      add_claim(token_config, "azp", nil, &(&1 in authorized_parties))
    else
      token_config
    end
  end

  @doc """
  Verifies a Clerk JWT and validates its claims.

  Options:

    * `:config` - the `%Clerk.Config{}` to verify against.
    * `:issuer` - override the expected `iss` claim.
    * `:audience` / `:audiences` - expected `aud` claim value(s). A token whose
      `aud` claim does not contain one of the expected values is rejected.
    * `:required_scopes` - list of scopes (checked against `scope` or `sc`).
    * `:leeway` - clock skew leeway in seconds.
    * `:jwks` - explicit list of JWK maps, bypassing the fetching strategy.

  Returns `{:ok, claims}` or `{:error, reason}`.
  """
  def verify_and_validate(token, opts \\ [])

  def verify_and_validate(token, opts) when is_binary(token) do
    config = config(opts)

    with {:ok, header} <- decode_header(token),
         {:ok, algorithm} <- validate_algorithm(header),
         {:ok, keys} <- signing_keys(config, header, opts),
         {:ok, claims} <- verify_signature(token, header, algorithm, keys, config, opts) do
      with :ok <- validate_audience(claims, opts),
           :ok <- validate_scopes(claims, opts) do
        {:ok, claims}
      end
    end
  end

  def verify_and_validate(_token, _opts), do: {:error, :missing_token}

  def verify_and_validate!(token, opts \\ []) do
    case verify_and_validate(token, opts) do
      {:ok, claims} ->
        claims

      {:error, %Joken.Error{} = error} ->
        raise error

      {:error, reason} ->
        raise Joken.Error, [:bad_verify_and_validate, reason: reason]
    end
  end

  @doc """
  The Session object is an abstraction over an HTTP session. It models the period of information exchange between a user and your server. Sessions are created when a user successfully goes through the sign in or sign up flows.

  https://clerk.com/docs/reference/clerkjs/session
  """
  def list(params, opts \\ []) do
    Clerk.HTTP.get("/v1/sessions", params, opts)
  end

  @doc """
  Retrieve the details of a session
  """
  def get(id, opts \\ []) do
    Clerk.HTTP.get("/v1/sessions/#{id}", %{}, opts)
  end

  @doc """
  Sets the status of a session as "revoked", which is an unauthenticated state. In multi-session mode, a revoked session will still be returned along with its client object, however the user will need to sign in again.
  """
  def revoke(id, opts \\ []) do
    Clerk.HTTP.post("/v1/sessions/#{id}/revoke", %{}, %{}, opts)
  end

  @doc """
  Creates a JSON Web Token(JWT) based on a session and a JWT Template name defined for your instance
  """
  def create_session_from_jwt_template(session_id, jwt_template, opts \\ []) do
    Clerk.HTTP.post("/v1/sessions/#{session_id}/tokens/#{jwt_template}", %{}, %{}, opts)
  end

  defp config(opts) do
    case Keyword.get(opts, :config) do
      %Config{} = config -> config
      nil -> Config.default()
    end
  end

  defp decode_header(token) do
    with [header_b64, _payload_b64, _signature] <- String.split(token, "."),
         {:ok, json} <- decode_base64(header_b64),
         {:ok, header} <- Jason.decode(json),
         true <- is_map(header) do
      {:ok, header}
    else
      _ -> {:error, :malformed_token}
    end
  end

  defp decode_base64(encoded) do
    case Base.url_decode64(encoded, padding: false) do
      {:ok, decoded} -> {:ok, decoded}
      :error -> Base.url_decode64(encoded, padding: true)
    end
  end

  defp validate_algorithm(%{"alg" => algorithm}) when algorithm in @allowed_algorithms,
    do: {:ok, algorithm}

  defp validate_algorithm(_header), do: {:error, :unsupported_algorithm}

  defp signing_keys(config, header, opts) do
    case Keyword.get(opts, :jwks) do
      keys when is_list(keys) ->
        select_keys(keys, header)

      _ ->
        with {:ok, keys} <- fetch_keys(config, opts, false) do
          case select_keys(keys, header) do
            {:ok, selected} when selected != [] ->
              {:ok, selected}

            _ ->
              with {:ok, fresh} <- fetch_keys(config, opts, true) do
                select_keys(fresh, header)
              end
          end
        end
    end
  end

  defp fetch_keys(config, opts, force_refresh) do
    strategy = Keyword.get(opts, :fetching_strategy, config.fetching_strategy)

    case Keyword.get(opts, :jwks_url) do
      url when is_binary(url) ->
        FetchingStrategy.get_keys(strategy,
          jwks_url: url,
          http_name: config.http_name,
          force_refresh: force_refresh
        )

      _ ->
        FetchingStrategy.get_keys(strategy,
          domain: config.domain,
          http_name: config.http_name,
          force_refresh: force_refresh
        )
    end
  end

  defp select_keys(keys, header) do
    kid = header["kid"]
    alg = header["alg"]

    matching =
      Enum.filter(keys, fn key ->
        kid_matches? = not is_binary(kid) or key["kid"] == kid
        use_matches? = not is_binary(key["use"]) or key["use"] == "sig"
        alg_matches? = not is_binary(key["alg"]) or key["alg"] == alg
        kid_matches? and use_matches? and alg_matches?
      end)

    if matching == [] do
      {:error, :no_matching_key}
    else
      {:ok, matching}
    end
  end

  defp verify_signature(token, _header, algorithm, keys, config, opts) do
    token_config = token_config_for(config, opts)

    result =
      Enum.reduce_while(keys, {:error, :invalid_signature}, fn jwk, _acc ->
        case signer_for(jwk, algorithm) do
          {:ok, signer} ->
            case Joken.verify_and_validate(token_config, token, signer, %{}, []) do
              {:ok, claims} -> {:halt, {:ok, claims}}
              {:error, reason} -> {:cont, {:error, reason}}
            end

          {:error, reason} ->
            {:cont, {:error, reason}}
        end
      end)

    result
  end

  defp signer_for(jwk, algorithm) do
    key_fields = ~w(kty n e d p q dp dq qi crv x y k)

    key =
      jwk
      |> Map.take(key_fields)
      |> Map.put("kty", jwk["kty"])

    if is_binary(key["kty"]) do
      {:ok, Joken.Signer.create(algorithm, key)}
    else
      {:error, :invalid_jwk}
    end
  rescue
    error -> {:error, {:invalid_jwk, error}}
  end

  defp validate_audience(claims, opts) do
    expected = Keyword.get(opts, :audience) || Keyword.get(opts, :audiences)

    case normalize_expected_audience(expected) do
      [] ->
        :ok

      expected_list ->
        token_audience = claims["aud"]

        valid? =
          case token_audience do
            audience when is_binary(audience) -> audience in expected_list
            audiences when is_list(audiences) -> Enum.any?(audiences, &(&1 in expected_list))
            _ -> false
          end

        if valid?, do: :ok, else: {:error, :invalid_audience}
    end
  end

  defp normalize_expected_audience(nil), do: []
  defp normalize_expected_audience(value) when is_binary(value), do: [value]

  defp normalize_expected_audience(values) when is_list(values),
    do: Enum.filter(values, &is_binary/1)

  defp normalize_expected_audience(_), do: []

  defp validate_scopes(claims, opts) do
    required =
      opts
      |> Keyword.get(:required_scopes, [])
      |> List.wrap()
      |> Enum.filter(&is_binary/1)

    case required do
      [] ->
        :ok

      required ->
        granted = granted_scopes(claims)
        missing = Enum.reject(required, &(&1 in granted))

        if missing == [], do: :ok, else: {:error, {:insufficient_scope, missing}}
    end
  end

  defp granted_scopes(claims) do
    scope_claim = claims["scope"] || claims["sc"]

    cond do
      is_binary(scope_claim) -> String.split(scope_claim, ~r/\s+/, trim: true)
      is_list(scope_claim) -> Enum.filter(scope_claim, &is_binary/1)
      true -> []
    end
  end
end
