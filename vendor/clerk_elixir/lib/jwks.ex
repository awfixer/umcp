defmodule Clerk.JWKS do
  @moduledoc """
  Retrieve JSON Web Key Sets for Clerk instances.

  `get/1` uses the Clerk Backend API (`/v1/jwks`). `fetch/2` retrieves the
  Frontend API's public JWKS document (`/.well-known/jwks.json`), which is what
  token verification uses.
  """

  alias Clerk.HTTP

  @default_ttl_ms 300_000
  @user_agent "clerk_elixir/2.0.0"

  @doc """
  Retrieve the JSON Web Key Set of the instance from the Backend API.
  """
  def get(opts \\ []) do
    HTTP.get("/v1/jwks", %{}, opts)
  end

  @doc """
  Fetch the Frontend API JWKS document.

  Options:

    * `:http_name` - Finch pool name. Defaults to `ClerkHTTP`.
    * `:receive_timeout` - request timeout in milliseconds. Defaults to 5000.

  Returns `{:ok, keys}` where `keys` is the list of JWK maps, or `{:error, reason}`.
  """
  @spec fetch(String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def fetch(jwks_url, opts \\ []) do
    http_name = Keyword.get(opts, :http_name, ClerkHTTP)
    timeout = Keyword.get(opts, :receive_timeout, 5_000)

    request =
      Finch.build(:get, jwks_url, [
        {"accept", "application/json"},
        {"user-agent", @user_agent}
      ])

    try do
      case Finch.request(request, http_name, receive_timeout: timeout) do
        {:ok, %Finch.Response{status: 200, body: body}} ->
          parse_keys(body)

        {:ok, %Finch.Response{status: status}} ->
          {:error, {:http_error, status}}

        {:error, reason} ->
          {:error, {:request_failed, reason}}
      end
    rescue
      error -> {:error, {:request_failed, error}}
    catch
      :exit, reason -> {:error, {:request_failed, reason}}
    end
  end

  @doc false
  @spec parse_keys(binary()) :: {:ok, [map()]} | {:error, term()}
  def parse_keys(body) do
    case Jason.decode(body) do
      {:ok, %{"keys" => keys}} when is_list(keys) ->
        {:ok, Enum.filter(keys, &is_map/1)}

      {:ok, _other} ->
        {:error, :invalid_jwks}

      {:error, reason} ->
        {:error, {:decode_failed, reason}}
    end
  end

  @doc false
  def default_ttl_ms, do: @default_ttl_ms
end
