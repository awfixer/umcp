defmodule Clerk.Session.FetchingStrategy do
  @moduledoc """
  Caches the JWKS document for a Clerk instance and hands out signing keys.

  The strategy is a `GenServer` supervised by `Clerk`. It fetches keys
  synchronously on startup when `first_fetch_sync: true` is passed (the
  default), refreshes them lazily after `:ttl_ms`, and falls back to the last
  known keys if a refresh fails while cached keys are still available.

  Custom strategies for named Clerk instances can be declared with:

      defmodule MyApp.Clerk.FetchingStrategy do
        use Clerk.Session.FetchingStrategy
      end

  and passed as `fetching_strategy: MyApp.Clerk.FetchingStrategy`.
  """

  use GenServer

  alias Clerk.JWKS

  @default_ttl_ms 300_000

  @doc """
  Injects the default `child_spec/1` and `start_link/1` implementations.
  """
  defmacro __using__(_opts) do
    quote do
      def child_spec(opts) do
        Clerk.Session.FetchingStrategy.child_spec(opts)
      end

      def start_link(opts) do
        Clerk.Session.FetchingStrategy.start_link(opts)
      end
    end
  end

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Returns the cached keys, refreshing them when the cache is stale or empty.

  `server` is the registered name of a fetching strategy process. When the
  process is not running, keys are fetched directly.
  """
  @spec get_keys(atom() | pid(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def get_keys(server \\ __MODULE__, opts \\ []) do
    case GenServer.whereis(server) do
      pid when is_pid(pid) ->
        GenServer.call(
          pid,
          {:get_keys, Keyword.get(opts, :force_refresh, false), Keyword.get(opts, :jwks_url)},
          10_000
        )

      nil ->
        fetch_direct(opts)
    end
  catch
    :exit, _reason -> fetch_direct(opts)
  end

  @doc """
  Clears cached keys, forcing the next call to fetch a fresh JWKS document.
  """
  @spec clear(atom() | pid()) :: :ok
  def clear(server \\ __MODULE__) do
    case GenServer.whereis(server) do
      pid when is_pid(pid) -> GenServer.call(pid, :clear, 5_000)
      nil -> :ok
    end
  catch
    :exit, _reason -> :ok
  end

  @impl true
  def init(opts) do
    state = %{
      jwks_url: Keyword.get(opts, :jwks_url),
      http_name: Keyword.get(opts, :http_name, ClerkHTTP),
      config: Keyword.get(opts, :config),
      ttl_ms: Keyword.get(opts, :ttl_ms, @default_ttl_ms),
      receive_timeout: Keyword.get(opts, :receive_timeout, 5_000),
      keys: [],
      fetched_at: nil
    }

    state =
      if Keyword.get(opts, :first_fetch_sync, true) and Keyword.get(opts, :should_start) != false do
        case refresh(state) do
          {:ok, new_state} -> new_state
          {:error, _reason, new_state} -> new_state
        end
      else
        state
      end

    {:ok, state}
  end

  @impl true
  def handle_call({:get_keys, force_refresh, jwks_url_override}, _from, state) do
    url_changed? =
      is_binary(jwks_url_override) and jwks_url_override != "" and
        jwks_url_override != state.jwks_url

    state =
      if is_binary(jwks_url_override) and jwks_url_override != "" do
        %{state | jwks_url: jwks_url_override}
      else
        state
      end

    stale? =
      force_refresh or url_changed? or state.keys == [] or state.fetched_at == nil or
        System.monotonic_time(:millisecond) - state.fetched_at >= state.ttl_ms

    if stale? do
      case refresh(state) do
        {:ok, new_state} ->
          {:reply, {:ok, new_state.keys}, new_state}

        {:error, reason, new_state} ->
          if new_state.keys != [] and not force_refresh do
            {:reply, {:ok, new_state.keys}, new_state}
          else
            {:reply, {:error, reason}, new_state}
          end
      end
    else
      {:reply, {:ok, state.keys}, state}
    end
  end

  def handle_call(:clear, _from, state) do
    {:reply, :ok, %{state | keys: [], fetched_at: nil}}
  end

  defp refresh(state) do
    case state.jwks_url do
      url when is_binary(url) and url != "" ->
        fetch_opts = [http_name: state.http_name, receive_timeout: state.receive_timeout]

        case JWKS.fetch(url, fetch_opts) do
          {:ok, keys} ->
            {:ok, %{state | keys: keys, fetched_at: System.monotonic_time(:millisecond)}}

          {:error, reason} ->
            {:error, reason, state}
        end

      _ ->
        {:error, :missing_jwks_url, state}
    end
  end

  defp fetch_direct(opts) do
    url =
      Keyword.get(opts, :jwks_url) ||
        case Keyword.get(opts, :domain) do
          domain when is_binary(domain) and domain != "" ->
            "#{Clerk.Config.frontend_api_url_from_domain(domain)}/.well-known/jwks.json"

          _ ->
            nil
        end

    if is_binary(url) do
      JWKS.fetch(url,
        http_name: Keyword.get(opts, :http_name, ClerkHTTP),
        receive_timeout: Keyword.get(opts, :receive_timeout, 5_000)
      )
    else
      {:error, :missing_jwks_url}
    end
  end
end
