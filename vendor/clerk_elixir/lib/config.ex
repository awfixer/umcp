defmodule Clerk.Config do
  @moduledoc """
  Configuration for a Clerk tenant connection.

  Build a config with `new/1`, start the supervisor with `{Clerk, config}`, and
  pass the same struct to API calls and plugs via the `config:` option.

  ## Examples

      config =
        Clerk.Config.new(
          name: AppA.Clerk,
          domain: "app-a.clerk.accounts.dev",
          secret_key: System.fetch_env!("APP_A_CLERK_SECRET_KEY"),
          fetching_strategy: AppA.Clerk.FetchingStrategy
        )

      children = [{Clerk, config}]
      Clerk.User.list(%{}, config: config)
  """

  alias Clerk.Session.FetchingStrategy

  @enforce_keys [:domain]
  defstruct [
    :domain,
    :secret_key,
    :authorized_parties,
    :should_start,
    :issuer,
    :audience,
    fetching_strategy: FetchingStrategy,
    http_name: nil,
    name: Clerk
  ]

  @type t :: %__MODULE__{
          domain: String.t(),
          secret_key: String.t() | nil,
          authorized_parties: [String.t()] | nil,
          issuer: String.t() | nil,
          audience: String.t() | [String.t()] | nil,
          fetching_strategy: module(),
          http_name: atom(),
          name: atom()
        }

  @doc """
  Builds a `%Clerk.Config{}` from keyword options.

  Required:

    * `:domain` - the Clerk Frontend API domain (e.g. `"app.clerk.accounts.dev"`)

  Optional:

    * `:name` - supervisor and process name. Defaults to `Clerk`.
    * `:secret_key` - Backend API secret key.
    * `:authorized_parties` - allowlist for JWT `azp` claim validation.
    * `:issuer` - expected JWT `iss` claim. Defaults to `"https://<domain>"`.
    * `:audience` - expected JWT `aud` claim (string or list of accepted values).
    * `:fetching_strategy` - JWKS fetching strategy module. Required when `:name`
      is not `Clerk`.
    * `:http_name` - Finch pool name. Derived from `:name` when omitted.
  """
  def new(opts) when is_list(opts) do
    name = Keyword.get(opts, :name, Clerk)
    fetching_strategy = Keyword.get(opts, :fetching_strategy, FetchingStrategy)
    http_name = Keyword.get(opts, :http_name, http_name(name))

    struct!(__MODULE__,
      name: name,
      domain: Keyword.fetch!(opts, :domain),
      secret_key: Keyword.get(opts, :secret_key),
      authorized_parties: Keyword.get(opts, :authorized_parties),
      issuer: Keyword.get(opts, :issuer),
      audience: Keyword.get(opts, :audience),
      fetching_strategy: fetching_strategy,
      http_name: http_name,
      should_start: Keyword.get(opts, :should_start)
    )
  end

  @doc """
  Returns the default config built from `config :clerk` application config.

  Equivalent to passing `Application.get_all_env(:clerk)` to `{Clerk, ...}`.
  Used automatically when API calls omit `config:`.
  """
  def default do
    new(
      domain: Application.get_env(:clerk, :domain),
      secret_key: Application.get_env(:clerk, :secret_key),
      authorized_parties: Application.get_env(:clerk, :authorized_parties),
      issuer: Application.get_env(:clerk, :issuer),
      audience: Application.get_env(:clerk, :audience)
    )
  end

  @doc """
  Returns the expected issuer for the config.

  Defaults to the Frontend API origin (`https://<domain>`) unless `:issuer` was
  configured explicitly.
  """
  @spec issuer(t()) :: String.t() | nil
  def issuer(%__MODULE__{issuer: issuer}) when is_binary(issuer) and issuer != "", do: issuer

  def issuer(%__MODULE__{domain: domain}) when is_binary(domain) and domain != "",
    do: frontend_api_url_from_domain(domain)

  def issuer(_config), do: nil

  @doc """
  Returns the Frontend API origin for the config.
  """
  @spec frontend_api_url(t()) :: String.t()
  def frontend_api_url(%__MODULE__{domain: domain}) when is_binary(domain),
    do: frontend_api_url_from_domain(domain)

  def frontend_api_url(_config), do: ""

  @doc """
  Normalizes a Clerk domain or URL into an origin URL.

  Local development hosts (`localhost`, `127.0.0.1`, `::1`) default to
  `http://`; all other hosts default to `https://`.
  """
  @spec frontend_api_url_from_domain(String.t()) :: String.t()
  def frontend_api_url_from_domain(domain) when is_binary(domain) do
    trimmed = domain |> String.trim() |> String.trim_trailing("/")

    cond do
      String.starts_with?(trimmed, "http://") ->
        trimmed

      String.starts_with?(trimmed, "https://") ->
        trimmed

      local_domain?(trimmed) ->
        "http://" <> trimmed

      true ->
        "https://" <> trimmed
    end
  end

  defp local_domain?(domain) do
    host = domain |> String.split(":", parts: 2) |> hd()

    host in ["localhost", "127.0.0.1", "::1", "[::1]"] or
      String.starts_with?(host, "127.")
  end

  @doc false
  def validate(%__MODULE__{name: Clerk}), do: :ok

  def validate(%__MODULE__{name: name, fetching_strategy: FetchingStrategy}) do
    {:error, {:missing_fetching_strategy, name}}
  end

  def validate(%__MODULE__{}), do: :ok

  defp http_name(Clerk), do: ClerkHTTP
  defp http_name(name), do: Module.concat(name, HTTP)
end
