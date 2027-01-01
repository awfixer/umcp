defmodule Ex.MCP.Server do
  @moduledoc """
  Stateless Model Context Protocol server for the hex.pm and hexdocs.pm tools.

  Supports both the legacy `initialize` lifecycle (protocol versions up to
  `2025-11-25`) and the per-request `2026-07-28` lifecycle with
  `server/discover` and `resultType` discriminators.
  """

  alias Ex.{Error, MCP.Tools, RegistryClient}

  @legacy_versions ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]
  @all_versions @legacy_versions ++ ["2026-07-28"]
  @latest_initialize_version "2025-11-25"
  @modern_version "2026-07-28"
  @default_search_limit 10
  @max_search_limit 100
  @default_versions_limit 20
  @max_versions_limit 100
  @default_content_chars 20_000
  @max_content_chars 200_000

  @instructions "MCP server for Hex package discovery and documentation. Use it to search hex.pm packages, inspect package metadata, versions, and dependencies, and fetch live hexdocs.pm documentation and package readmes."

  defstruct client: nil,
            name: "ex",
            version: "0.1.0",
            instructions: @instructions

  @type t :: %__MODULE__{
          client: RegistryClient.t(),
          name: String.t(),
          version: String.t(),
          instructions: String.t()
        }

  @doc """
  Create a server backed by the public hex.pm and hexdocs.pm endpoints, or by
  an injected client in `:client`.
  """
  @spec new(keyword()) :: t()
  def new(opts \\ []) do
    client =
      Keyword.get(opts, :client) ||
        Application.get_env(:ex, :registry_client) ||
        case RegistryClient.new() do
          {:ok, client} -> client
          {:error, error} -> raise error
        end

    %__MODULE__{
      client: client,
      name: Keyword.get(opts, :name, "ex"),
      version: Keyword.get(opts, :version, "0.1.0"),
      instructions: Keyword.get(opts, :instructions, @instructions)
    }
  end

  @doc """
  Create a server backed by a specific registry client.
  """
  @spec with_client(RegistryClient.t(), keyword()) :: t()
  def with_client(client, opts \\ []) do
    new(Keyword.put(opts, :client, client))
  end

  @doc """
  The supported protocol versions, oldest first.
  """
  @spec supported_protocol_versions() :: [String.t()]
  def supported_protocol_versions, do: @all_versions

  @doc """
  Handles a raw JSON-RPC request body.

  Returns `{:ok, response}` where `response` is a map, a list (batch), or `nil`
  for notifications, or `{:parse_error, error_response}` when the body is not
  valid JSON.
  """
  @spec handle_raw(t(), String.t(), map()) ::
          {:ok, map() | list() | nil} | {:parse_error, map()}
  def handle_raw(%__MODULE__{} = server, body, ctx \\ %{}) do
    case Jason.decode(body) do
      {:ok, decoded} ->
        {:ok, handle_message(server, decoded, ctx)}

      {:error, _reason} ->
        {:parse_error, error_response(nil, -32700, "Parse error")}
    end
  end

  @doc """
  Handles a decoded JSON-RPC message (a single map or a batch list).
  """
  @spec handle_message(t(), term(), map()) :: map() | list() | nil
  def handle_message(server, message, ctx \\ %{})

  def handle_message(%__MODULE__{} = server, messages, ctx) when is_list(messages) do
    case messages do
      [] ->
        error_response(nil, -32600, "Invalid Request")

      _ ->
        replies =
          messages
          |> Enum.map(&handle_single(server, &1, ctx))
          |> Enum.reject(&is_nil/1)

        case replies do
          [] -> nil
          list -> list
        end
    end
  end

  def handle_message(%__MODULE__{} = server, message, ctx) when is_map(message) do
    handle_single(server, message, ctx)
  end

  def handle_message(%__MODULE__{}, _message, _ctx) do
    error_response(nil, -32600, "Invalid Request")
  end

  @doc """
  Convenience helper to invoke a tool directly.
  """
  @spec call_tool(t(), String.t(), map(), map()) :: map()
  def call_tool(%__MODULE__{} = server, name, arguments, ctx \\ %{}) do
    params = %{"name" => name, "arguments" => arguments}

    case tools_call(server, params, ctx) do
      {:ok, result} -> result
      {:error, code, message} -> error_response(1, code, message)
    end
  end

  defp handle_single(server, message, ctx) when is_map(message) do
    id = Map.get(message, "id")
    has_id? = Map.has_key?(message, "id")
    method = Map.get(message, "method")
    params = Map.get(message, "params")

    cond do
      Map.get(message, "jsonrpc") != "2.0" or not is_binary(method) ->
        error_response(id, -32600, "Invalid Request")

      not has_id? or String.starts_with?(method, "notifications/") ->
        # Notification: process side-effect-free notifications silently.
        nil

      true ->
        case dispatch(server, method, params, ctx) do
          {:ok, result} ->
            %{"jsonrpc" => "2.0", "id" => id, "result" => result}

          {:error, code, error_message} ->
            error_response(id, code, error_message)
        end
    end
  end

  defp handle_single(_server, _message, _ctx) do
    error_response(nil, -32600, "Invalid Request")
  end

  defp dispatch(server, "initialize", params, _ctx) do
    initialize(server, params)
  end

  defp dispatch(server, "server/discover", _params, _ctx) do
    {:ok,
     %{
       "resultType" => "complete",
       "supportedVersions" => @all_versions,
       "capabilities" => %{"tools" => %{}},
       "instructions" => server.instructions,
       "ttlMs" => 0,
       "cacheScope" => "private",
       "_meta" => %{
         "io.modelcontextprotocol/serverInfo" => %{
           "name" => server.name,
           "version" => server.version
         }
       }
     }}
  end

  defp dispatch(_server, "ping", _params, ctx) do
    if modern?(ctx) do
      {:error, -32601, "Method not found"}
    else
      {:ok, %{}}
    end
  end

  defp dispatch(_server, "tools/list", params, ctx) do
    cond do
      params != nil and not is_map(params) ->
        {:error, -32602, "Invalid params: expected an object"}

      is_map(params) and Map.get(params, "cursor") not in [nil] ->
        {:error, -32602, "Invalid params: unexpected cursor"}

      true ->
        result = %{"tools" => Tools.all()}
        {:ok, shape_result(result, ctx)}
    end
  end

  defp dispatch(server, "tools/call", params, ctx) do
    tools_call(server, params, ctx)
  end

  defp dispatch(_server, _method, _params, _ctx) do
    {:error, -32601, "Method not found"}
  end

  defp initialize(server, params) when is_map(params) do
    case Map.get(params, "protocolVersion") do
      requested when is_binary(requested) ->
        protocol_version = negotiate_version(requested)

        {:ok,
         %{
           "protocolVersion" => protocol_version,
           "capabilities" => %{"tools" => %{"listChanged" => true}},
           "serverInfo" => %{"name" => server.name, "version" => server.version},
           "instructions" => server.instructions
         }}

      nil ->
        {:error, -32602, "Invalid params: missing field `protocolVersion`"}

      _other ->
        {:error, -32602, "Invalid params: `protocolVersion` must be a string"}
    end
  end

  defp initialize(_server, _params) do
    {:error, -32602, "Invalid params: expected an object"}
  end

  @doc false
  def negotiate_version(requested) when requested in @legacy_versions, do: requested
  def negotiate_version(_requested), do: @latest_initialize_version

  defp tools_call(server, params, ctx) when is_map(params) do
    name = Map.get(params, "name")
    arguments = Map.get(params, "arguments") || %{}

    cond do
      not is_binary(name) ->
        {:error, -32602, "Invalid params: missing field `name`"}

      name not in Tools.names() ->
        {:error, -32602, "tool not found"}

      not is_map(arguments) ->
        {:error, -32602, "Invalid params: `arguments` must be an object"}

      true ->
        case run_tool(server, name, arguments) do
          {:ok, output} ->
            {:ok, success_result(output, ctx)}

          {:tool_error, message} ->
            {:ok, tool_error_result(message, ctx)}

          {:error, code, message} ->
            {:error, code, message}
        end
    end
  end

  defp tools_call(_server, _params, _ctx) do
    {:error, -32602, "Invalid params: expected an object"}
  end

  defp run_tool(server, "search_packages", args) do
    with {:ok, query} <- arg_string(args, "query"),
         {:ok, limit} <- arg_optional_nonneg_int(args, "limit"),
         {:ok, limit} <- resolve_limit(limit, @default_search_limit, @max_search_limit, "limit") do
      wrap_client(RegistryClient.search_packages(server.client, query, limit))
    end
  end

  defp run_tool(server, "get_package_info", args) do
    with {:ok, name} <- arg_string(args, "name") do
      wrap_client(RegistryClient.get_package_info(server.client, name))
    end
  end

  defp run_tool(server, "get_package_versions", args) do
    with {:ok, name} <- arg_string(args, "name"),
         {:ok, limit} <- arg_optional_nonneg_int(args, "limit"),
         {:ok, limit} <-
           resolve_limit(limit, @default_versions_limit, @max_versions_limit, "limit") do
      wrap_client(RegistryClient.get_package_versions(server.client, name, limit))
    end
  end

  defp run_tool(server, "get_package_dependencies", args) do
    with {:ok, name} <- arg_string(args, "name"),
         {:ok, version} <- arg_optional_string(args, "version") do
      wrap_client(RegistryClient.get_package_dependencies(server.client, name, version))
    end
  end

  defp run_tool(server, "get_package_documentation", args) do
    with {:ok, name} <- arg_string(args, "name"),
         {:ok, version} <- arg_optional_string(args, "version") do
      wrap_client(RegistryClient.get_package_documentation(server.client, name, version))
    end
  end

  defp run_tool(server, "get_package_readme", args) do
    with {:ok, name} <- arg_string(args, "name"),
         {:ok, version} <- arg_optional_string(args, "version"),
         {:ok, max_chars} <- arg_optional_nonneg_int(args, "max_chars"),
         {:ok, max_chars} <-
           resolve_limit(max_chars, @default_content_chars, @max_content_chars, "max_chars") do
      wrap_client(RegistryClient.get_package_readme(server.client, name, version, max_chars))
    end
  end

  defp run_tool(server, "get_package_docs", args) do
    with {:ok, name} <- arg_string(args, "name"),
         {:ok, version} <- arg_optional_string(args, "version"),
         {:ok, page} <- arg_optional_string(args, "page"),
         {:ok, max_chars} <- arg_optional_nonneg_int(args, "max_chars"),
         {:ok, max_chars} <-
           resolve_limit(max_chars, @default_content_chars, @max_content_chars, "max_chars") do
      wrap_client(
        RegistryClient.get_package_docs(server.client, name, version, page, max_chars)
      )
    end
  end

  defp wrap_client({:ok, output}), do: {:ok, output}
  defp wrap_client({:error, %Error{} = error}), do: {:tool_error, Exception.message(error)}
  defp wrap_client({:error, other}), do: {:tool_error, inspect(other)}

  defp resolve_limit(nil, default, _max, _field), do: {:ok, default}

  defp resolve_limit(value, _default, max, field) when is_integer(value) do
    if value >= 1 and value <= max do
      {:ok, value}
    else
      {:tool_error, "#{field} must be between 1 and #{max}"}
    end
  end

  defp arg_string(args, key) do
    case Map.fetch(args, key) do
      {:ok, value} when is_binary(value) -> {:ok, value}
      {:ok, _value} -> {:error, -32602, "Invalid params: `#{key}` must be a string"}
      :error -> {:error, -32602, "Invalid params: missing field `#{key}`"}
    end
  end

  defp arg_optional_string(args, key) do
    case Map.get(args, key) do
      nil -> {:ok, nil}
      value when is_binary(value) -> {:ok, value}
      _value -> {:error, -32602, "Invalid params: `#{key}` must be a string"}
    end
  end

  defp arg_optional_nonneg_int(args, key) do
    case Map.get(args, key) do
      nil -> {:ok, nil}
      value when is_integer(value) and value >= 0 -> {:ok, value}
      value when is_integer(value) -> {:error, -32602, "Invalid params: `#{key}` must be a non-negative integer"}
      _value -> {:error, -32602, "Invalid params: `#{key}` must be an integer"}
    end
  end

  defp success_result(output, ctx) do
    structured = stringify_keys(output)

    %{
      "content" => [%{"type" => "text", "text" => Jason.encode!(structured)}],
      "structuredContent" => structured,
      "isError" => false
    }
    |> shape_result(ctx)
  end

  defp tool_error_result(message, ctx) do
    %{
      "content" => [%{"type" => "text", "text" => message}],
      "isError" => true
    }
    |> shape_result(ctx)
  end

  defp shape_result(result, ctx) do
    if modern?(ctx) do
      result
      |> Map.put("resultType", "complete")
      |> maybe_add_cache_hints()
    else
      result
    end
  end

  defp maybe_add_cache_hints(%{"tools" => _} = result) do
    Map.merge(result, %{"ttlMs" => 0, "cacheScope" => "private"})
  end

  defp maybe_add_cache_hints(result), do: result

  defp modern?(ctx) do
    case Map.get(ctx, :protocol_version) do
      version when is_binary(version) -> version >= @modern_version
      _ -> false
    end
  end

  defp error_response(id, code, message) do
    %{
      "jsonrpc" => "2.0",
      "id" => id,
      "error" => %{"code" => code, "message" => message}
    }
  end

  defp stringify_keys(value) when is_map(value) do
    Map.new(value, fn {key, val} -> {to_string(key), stringify_keys(val)} end)
  end

  defp stringify_keys(value) when is_list(value), do: Enum.map(value, &stringify_keys/1)
  defp stringify_keys(value), do: value
end
