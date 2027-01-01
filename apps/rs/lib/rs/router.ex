defmodule Rs.Router do
  @moduledoc """
  Plug router for the Streamable HTTP MCP endpoint, OAuth metadata endpoints,
  and the Fly health check.
  """

  @behaviour Plug

  import Plug.Conn

  alias Clerk.OAuth
  alias Rs.{Auth, MCP, Origin}

  @max_body_bytes 4 * 1024 * 1024
  @metadata_paths [
    "/.well-known/oauth-protected-resource",
    "/.well-known/oauth-protected-resource/mcp"
  ]
  @auth_server_metadata_path "/.well-known/oauth-authorization-server"
  @cors_headers [
    {"access-control-allow-origin", "*"},
    {"access-control-allow-methods", "GET, OPTIONS"},
    {"access-control-allow-headers", "*"},
    {"access-control-max-age", "86400"}
  ]

  @impl true
  def init(opts), do: Map.new(opts)

  @impl true
  def call(conn, opts) do
    path = normalize_path(conn.request_path)

    case {conn.method, path} do
      {"GET", "/healthz"} ->
        healthz(conn)

      _ ->
        guarded(conn, opts)
    end
  end

  defp normalize_path("/"), do: "/"

  defp normalize_path(path) do
    path
    |> String.trim_trailing("/")
    |> case do
      "" -> "/"
      trimmed -> trimmed
    end
  end

  defp healthz(conn) do
    conn
    |> put_resp_content_type("text/plain")
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> send_resp(200, "ok")
  end

  defp guarded(conn, opts) do
    expected_secret = origin_secret(opts)
    client_ip = Auth.request_ip(conn)
    presented_secret = origin_secret_from_conn(conn)

    cond do
      not Origin.authorize(client_ip, presented_secret, expected_secret) ->
        forbidden(conn)

      not host_allowed?(conn, opts) ->
        forbidden(conn)

      true ->
        conn
        |> put_resp_header("x-content-type-options", "nosniff")
        |> route(opts)
    end
  end

  defp route(conn, opts) do
    path = normalize_path(conn.request_path)

    cond do
      path in @metadata_paths ->
        metadata_route(conn, opts, path)

      path == @auth_server_metadata_path ->
        auth_server_metadata_route(conn, opts)

      path == "/mcp" ->
        mcp_route(conn, opts)

      true ->
        not_found(conn)
    end
  end

  defp metadata_route(conn, opts, _path) do
    case conn.method do
      "OPTIONS" ->
        conn
        |> put_cors_headers()
        |> put_resp_header("cache-control", "no-store")
        |> send_resp(204, "")

      "GET" ->
        config = Auth.load(opts)

        if Auth.configured?(config) do
          body = config |> Auth.protected_resource_metadata() |> Jason.encode!()

          conn
          |> put_cors_headers()
          |> put_resp_content_type("application/json")
          |> put_resp_header("cache-control", "no-store")
          |> send_resp(200, body)
        else
          json_error(conn, 503, "authentication is not configured", [])
        end

      _ ->
        method_not_allowed(conn, "GET, OPTIONS")
    end
  end

  defp auth_server_metadata_route(conn, opts) do
    case conn.method do
      "OPTIONS" ->
        conn
        |> put_cors_headers()
        |> put_resp_header("cache-control", "no-store")
        |> send_resp(204, "")

      "GET" ->
        config = Auth.load(opts)

        if Auth.configured?(config) do
          fetch_opts = [http_name: config.clerk_http_name || Rs.Finch]

          case OAuth.authorization_server_metadata(config.domain, fetch_opts) do
            {:ok, metadata} ->
              conn
              |> put_cors_headers()
              |> put_resp_content_type("application/json")
              |> put_resp_header("cache-control", "no-store")
              |> send_resp(200, Jason.encode!(metadata))

            {:error, _reason} ->
              json_error(conn, 502, "authorization server metadata unavailable", [])
          end
        else
          json_error(conn, 503, "authentication is not configured", [])
        end

      _ ->
        method_not_allowed(conn, "GET, OPTIONS")
    end
  end

  defp mcp_route(conn, opts) do
    case conn.method do
      "POST" ->
        config = Auth.load(opts)

        case Auth.authenticate(conn, config) do
          {:ok, claims} ->
            conn
            |> assign(:clerk_claims, claims)
            |> assign(:auth, claims)
            |> handle_mcp_post(opts, config)

          {:error, reason} ->
            auth_failure(conn, config, reason)
        end

      _ ->
        method_not_allowed(conn, "POST")
    end
  end

  defp handle_mcp_post(conn, opts, _config) do
    with :ok <- validate_content_type(conn),
         :ok <- validate_protocol_headers(conn),
         {:ok, body, conn} <- read_body_with_limit(conn, @max_body_bytes),
         :ok <- validate_protocol_body(conn, body) do
      server = server(opts)
      ctx = request_context(conn, body)

      case MCP.Server.handle_raw(server, body, ctx) do
        {:ok, nil} ->
          conn
          |> put_resp_header("cache-control", "no-store")
          |> send_resp(202, "")

        {:ok, response} ->
          send_json(conn, 200, response)

        {:parse_error, error} ->
          send_json(conn, 400, error)
      end
    else
      {:error, :unsupported_media_type} ->
        json_error(conn, 415, "unsupported media type", [{"allow", "POST"}])

      {:error, {:protocol, status, error}} ->
        send_json(conn, status, error)

      {:error, :too_large} ->
        json_error(conn, 413, "request body too large", [])

      {:error, reason} ->
        json_error(conn, 400, "invalid request: #{inspect(reason)}", [])
    end
  end


  defp validate_protocol_body(conn, body) do
    case Jason.decode(body) do
      {:ok, %{"method" => "initialize"} = message} ->
        case {get_req_header(conn, "mcp-protocol-version"), get_in(message, ["params", "protocolVersion"])} do
          {[header_version], body_version}
          when is_binary(body_version) and header_version != body_version ->
            header_mismatch_error(message, header_version, body_version)

          _ ->
            :ok
        end

      {:ok, message} when is_map(message) ->
        validate_meta_protocol_version(conn, message)

      _ ->
        :ok
    end
  end

  defp validate_meta_protocol_version(conn, message) do
    meta_version =
      get_in(message, ["params", "_meta", "io.modelcontextprotocol/protocolVersion"])

    case {get_req_header(conn, "mcp-protocol-version"), meta_version} do
      {[], version} when is_binary(version) ->
        {:error,
         {:protocol, 400,
          header_mismatch_response(
            message,
            "request _meta protocolVersion requires MCP-Protocol-Version header"
          )}}

      {[header_version], version} when is_binary(version) and header_version != version ->
        {:error,
         {:protocol, 400,
          header_mismatch_response(
            message,
            "MCP-Protocol-Version header (#{header_version}) does not match request _meta protocolVersion (#{version})"
          )}}

      {[_header_version], version} when is_binary(version) ->
        if version in MCP.Server.supported_protocol_versions() do
          :ok
        else
          {:error,
           {:protocol, 400,
            %{
              "jsonrpc" => "2.0",
              "id" => Map.get(message, "id"),
              "error" => %{
                "code" => -32022,
                "message" => "Unsupported protocol version",
                "data" => %{
                  "requested" => version,
                  "supported" => MCP.Server.supported_protocol_versions()
                }
              }
            }}}
        end

      _ ->
        :ok
    end
  end

  defp header_mismatch_error(message, header_version, body_version) do
    {:error,
     {:protocol, 400,
      header_mismatch_response(
        message,
        "MCP-Protocol-Version header (#{header_version}) does not match initialize protocolVersion (#{body_version})"
      )}}
  end

  defp header_mismatch_response(message, text) do
    %{
      "jsonrpc" => "2.0",
      "id" => Map.get(message, "id"),
      "error" => %{"code" => -32020, "message" => text}
    }
  end

  defp validate_content_type(conn) do
    case get_req_header(conn, "content-type") do
      [] ->
        :ok

      [value | _] ->
        media_type = value |> String.split(";", parts: 2) |> hd() |> String.trim() |> String.downcase()

        if media_type == "application/json" or String.ends_with?(media_type, "+json") do
          :ok
        else
          {:error, :unsupported_media_type}
        end
    end
  end

  defp validate_protocol_headers(conn) do
    versions = get_req_header(conn, "mcp-protocol-version")

    case versions do
      [] ->
        :ok

      [version] ->
        if version in MCP.Server.supported_protocol_versions() do
          :ok
        else
          {:error,
           {:protocol, 400,
            %{
              "jsonrpc" => "2.0",
              "id" => nil,
              "error" => %{
                "code" => -32022,
                "message" => "Bad Request: Unsupported MCP-Protocol-Version: #{version}"
              }
            }}}
        end

      _multiple ->
        {:error,
         {:protocol, 400,
          %{
            "jsonrpc" => "2.0",
            "id" => nil,
            "error" => %{
              "code" => -32020,
              "message" => "duplicate mcp-protocol-version header"
            }
          }}}
    end
  end

  defp request_context(conn, body) do
    header_version =
      case get_req_header(conn, "mcp-protocol-version") do
        [value | _] -> value
        [] -> nil
      end

    meta_version =
      case Jason.decode(body) do
        {:ok, %{"params" => %{"_meta" => %{"io.modelcontextprotocol/protocolVersion" => version}}}}
        when is_binary(version) ->
          version

        _ ->
          nil
      end

    version =
      cond do
        header_version != nil and meta_version != nil and header_version != meta_version ->
          # Header mismatch is rejected by the server below when needed; keep
          # the header version for shape decisions.
          header_version

        is_binary(meta_version) ->
          meta_version

        is_binary(header_version) ->
          header_version

        true ->
          "2025-03-26"
      end

    %{protocol_version: version, header_version: header_version, meta_version: meta_version}
  end

  defp server(opts) do
    Map.get(opts, :server) ||
      Application.get_env(:rs, :mcp_server) ||
      MCP.Server.new()
  end

  defp read_body_with_limit(conn, limit) do
    read_body_loop(conn, limit, [])
  end

  defp read_body_loop(_conn, remaining, _acc) when remaining < 0 do
    {:error, :too_large}
  end

  defp read_body_loop(conn, remaining, acc) do
    case read_body(conn, length: remaining, read_length: 1_000_000) do
      {:ok, chunk, conn} ->
        {:ok, IO.iodata_to_binary(Enum.reverse([chunk | acc])), conn}

      {:more, chunk, conn} ->
        remaining = remaining - byte_size(chunk)

        if remaining <= 0 do
          {:error, :too_large}
        else
          read_body_loop(conn, remaining, [chunk | acc])
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp auth_failure(conn, config, reason) do
    challenge_opts =
      case reason do
        :missing_token ->
          []

        :malformed_token ->
          [error: "invalid_token", error_description: "Malformed bearer token"]

        :invalid_token ->
          [error: "invalid_token", error_description: "Invalid or expired access token"]

        :not_configured ->
          []

        {:insufficient_scope, missing} ->
          [
            error: "insufficient_scope",
            error_description: "Missing required scope",
            scope: Enum.join(missing, " ")
          ]

        _other ->
          [error: "invalid_token", error_description: "Invalid access token"]
      end

    status = if match?({:insufficient_scope, _}, reason), do: 403, else: 401
    challenge = Auth.www_authenticate(config, challenge_opts)

    body =
      case reason do
        {:insufficient_scope, missing} ->
          %{
            "error" => "insufficient_scope",
            "error_description" => "Missing required scope",
            "scope" => Enum.join(missing, " ")
          }

        :invalid_token ->
          %{"error" => "invalid_token", "error_description" => "Invalid or expired access token"}

        :malformed_token ->
          %{"error" => "invalid_token", "error_description" => "Malformed bearer token"}

        _ ->
          %{"error" => "unauthorized", "error_description" => "Missing access token"}
      end

    conn
    |> put_resp_header("www-authenticate", challenge)
    |> send_json(status, body)
  end

  defp json_error(conn, status, message, extra_headers) do
    conn = Enum.reduce(extra_headers, conn, fn {k, v}, acc -> put_resp_header(acc, k, v) end)
    send_json(conn, status, %{"error" => message})
  end

  defp send_json(conn, status, body) do
    conn
    |> put_resp_content_type("application/json")
    |> put_resp_header("cache-control", "no-store")
    |> send_resp(status, Jason.encode!(body))
  end

  defp not_found(conn) do
    send_json(conn, 404, %{"error" => "not found", "endpoint" => "/mcp"})
  end

  defp forbidden(conn) do
    conn
    |> put_resp_content_type("text/plain")
    |> put_resp_header("cache-control", "no-store")
    |> send_resp(403, "forbidden")
  end

  defp method_not_allowed(conn, allow) do
    conn
    |> put_resp_header("allow", allow)
    |> send_json(405, %{"error" => "method not allowed"})
  end

  defp put_cors_headers(conn) do
    Enum.reduce(@cors_headers, conn, fn {name, value}, acc ->
      put_resp_header(acc, name, value)
    end)
  end

  defp origin_secret(opts) do
    case Map.fetch(opts, :origin_secret) do
      {:ok, secret} -> Origin.new(secret)
      :error -> Origin.secret_from_env()
    end
  end

  defp origin_secret_from_conn(conn) do
    canonical = get_req_header(conn, Origin.origin_secret_header())
    legacy = get_req_header(conn, Origin.legacy_origin_secret_header())

    case canonical ++ legacy do
      [value | _] -> value
      [] -> nil
    end
  end

  defp host_allowed?(conn, opts) do
    case Map.get(opts, :allowed_hosts, Application.get_env(:rs, :allowed_hosts)) do
      nil ->
        true

      [] ->
        true

      allowed when is_list(allowed) ->
        host = conn.host |> to_string() |> String.trim_leading("[") |> String.trim_trailing("]") |> String.downcase()
        Enum.any?(allowed, fn entry -> String.downcase(to_string(entry)) == host end)

      _ ->
        true
    end
  end

  @doc false
  def max_body_bytes, do: @max_body_bytes
end
