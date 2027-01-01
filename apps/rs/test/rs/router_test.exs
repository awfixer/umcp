defmodule Rs.RouterTest do
  use ExUnit.Case, async: false

  alias Rs.MCP
  alias Rs.TestSupport.{ClerkMock, MockUpstream}

  @origin_secret "s3cret"
  @resource_url "https://rs.umcp.app/mcp"

  setup do
    mock = MockUpstream.start()
    clerk = ClerkMock.start()
    server = MCP.Server.with_client(MockUpstream.client(mock))

    router_opts = [
      server: server,
      origin_secret: @origin_secret,
      allowed_hosts: nil,
      resource_url: @resource_url,
      clerk: %{
        domain: clerk.domain,
        issuer: clerk.issuer,
        jwks_url: clerk.jwks_url,
        audience: @resource_url
      },
      required_scopes: []
    ]

    port = start_router(router_opts)
    {:ok, mock: mock, clerk: clerk, router_opts: router_opts, port: port}
  end

  defp start_router(opts) do
    spec =
      Supervisor.child_spec(
        {Bandit, plug: {Rs.Router, opts}, port: 0, ip: {127, 0, 0, 1}},
        id: make_ref()
      )

    pid = start_supervised!(spec)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(pid)
    port
  end

  defp request(port, method, path, opts \\ []) do
    headers = [{"accept", "application/json"}] ++ Keyword.get(opts, :headers, [])

    headers =
      if Keyword.get(opts, :origin_header, true) do
        [{"x-rs-origin-secret", @origin_secret} | headers]
      else
        headers
      end

    body =
      case Keyword.get(opts, :body) do
        nil -> nil
        value when is_binary(value) -> value
        value -> Jason.encode!(value)
      end

    req = Finch.build(method, "http://127.0.0.1:#{port}#{path}", headers, body)

    {:ok, %Finch.Response{status: status, headers: resp_headers, body: resp_body}} =
      Finch.request(req, Rs.Finch, receive_timeout: 10_000)

    decoded =
      case Jason.decode(resp_body) do
        {:ok, json} -> json
        _ -> nil
      end

    %{
      status: status,
      headers:
        Map.new(resp_headers, fn {k, v} -> {String.downcase(k), v} end),
      body: resp_body,
      json: decoded
    }
  end

  defp mcp_body(method, params \\ %{}) do
    %{"jsonrpc" => "2.0", "id" => 1, "method" => method, "params" => params}
  end

  defp auth_headers(clerk, extra \\ []) do
    [{"content-type", "application/json"}, {"authorization", "Bearer #{ClerkMock.token(clerk)}"}] ++
      extra
  end

  test "healthz is unauthenticated and minimal", %{port: port} do
    response = request(port, :get, "/healthz", origin_header: false)
    assert response.status == 200
    assert response.body == "ok"
    assert response.headers["cache-control"] == "no-store"
  end

  test "origin guard enforces loopback, cloudflare ranges, and the shared secret", %{
    port: port,
    clerk: clerk
  } do
    body = mcp_body("ping")

    denied =
      request(port, :post, "/mcp",
        body: body,
        origin_header: false,
        headers: [{"content-type", "application/json"}, {"fly-client-ip", "104.16.1.1"}]
      )

    assert denied.status == 403
    assert denied.headers["cache-control"] == "no-store"

    wrong =
      request(port, :post, "/mcp",
        body: body,
        origin_header: false,
        headers: [
          {"content-type", "application/json"},
          {"fly-client-ip", "104.16.1.1"},
          {"x-rs-origin-secret", "wrong"}
        ]
      )

    assert wrong.status == 403

    non_cf =
      request(port, :post, "/mcp",
        body: body,
        headers: [
          {"content-type", "application/json"},
          {"fly-client-ip", "8.8.8.8"}
        ]
      )

    assert non_cf.status == 403

    allowed =
      request(port, :post, "/mcp",
        body: body,
        headers: [
          {"content-type", "application/json"},
          {"fly-client-ip", "104.16.1.1"},
          {"authorization", "Bearer #{ClerkMock.token(clerk)}"}
        ]
      )

    assert allowed.status == 200
  end

  test "legacy origin secret header is accepted", %{port: port, clerk: clerk} do
    response =
      request(port, :post, "/mcp",
        body: mcp_body("ping"),
        origin_header: false,
        headers: [
          {"content-type", "application/json"},
          {"x-mcprs-origin-secret", @origin_secret},
          {"authorization", "Bearer #{ClerkMock.token(clerk)}"}
        ]
      )

    assert response.status == 200
  end

  test "missing token returns 401 with RFC 9728 challenge", %{port: port} do
    response =
      request(port, :post, "/mcp",
        body: mcp_body("ping"),
        headers: [{"content-type", "application/json"}]
      )

    assert response.status == 401
    challenge = response.headers["www-authenticate"]
    assert challenge =~ "Bearer"

    assert challenge =~
             ~s(resource_metadata="https://rs.umcp.app/.well-known/oauth-protected-resource/mcp")

    assert response.headers["cache-control"] == "no-store"
  end

  test "invalid and wrong-audience tokens are rejected", %{
    port: port,
    clerk: clerk,
    router_opts: router_opts
  } do
    headers = [{"content-type", "application/json"}, {"authorization", "Bearer not-a-jwt"}]
    response = request(port, :post, "/mcp", body: mcp_body("ping"), headers: headers)
    assert response.status == 401
    assert response.headers["www-authenticate"] =~ ~s(error="invalid_token")

    other_port =
      start_router(
        Keyword.put(router_opts, :clerk, %{
          domain: clerk.domain,
          issuer: clerk.issuer,
          jwks_url: clerk.jwks_url,
          audience: "https://other.example/mcp"
        })
      )

    token = ClerkMock.token(clerk)

    wrong_aud =
      request(other_port, :post, "/mcp",
        body: mcp_body("ping"),
        headers: [{"content-type", "application/json"}, {"authorization", "Bearer #{token}"}]
      )

    assert wrong_aud.status == 401
  end

  test "valid token allows initialize, tools/list, and tools/call", %{
    port: port,
    clerk: clerk
  } do
    init =
      request(port, :post, "/mcp",
        body:
          mcp_body("initialize", %{
            "protocolVersion" => "2026-07-28",
            "capabilities" => %{},
            "clientInfo" => %{"name" => "test", "version" => "1"}
          }),
        headers: auth_headers(clerk)
      )

    assert init.status == 200
    assert init.json["result"]["serverInfo"]["name"] == "rs"
    assert init.json["result"]["protocolVersion"] == "2025-11-25"

    protocol = init.json["result"]["protocolVersion"]

    listed =
      request(port, :post, "/mcp",
        body: mcp_body("tools/list", %{}),
        headers: auth_headers(clerk, [{"mcp-protocol-version", protocol}])
      )

    assert listed.status == 200
    names = Enum.map(listed.json["result"]["tools"], & &1["name"])
    assert "get_crate_info" in names
    assert length(names) == 7

    info =
      request(port, :post, "/mcp",
        body:
          mcp_body("tools/call", %{
            "name" => "get_crate_info",
            "arguments" => %{"name" => "demo"}
          }),
        headers: auth_headers(clerk)
      )

    assert info.status == 200
    assert info.json["result"]["structuredContent"]["name"] == "demo"
    assert info.json["result"]["isError"] == false
    assert info.headers["cache-control"] == "no-store"
  end

  test "modern 2026-07-28 requests work with server/discover and resultType", %{
    port: port,
    clerk: clerk
  } do
    headers = auth_headers(clerk, [{"mcp-protocol-version", "2026-07-28"}])

    discover =
      request(port, :post, "/mcp",
        body: mcp_body("server/discover", %{}),
        headers: headers
      )

    assert discover.status == 200
    assert discover.json["result"]["resultType"] == "complete"
    assert "2026-07-28" in discover.json["result"]["supportedVersions"]

    listed =
      request(port, :post, "/mcp", body: mcp_body("tools/list", %{}), headers: headers)

    assert listed.status == 200
    assert listed.json["result"]["resultType"] == "complete"
    assert listed.json["result"]["ttlMs"] == 0
    assert listed.json["result"]["cacheScope"] == "private"

    call =
      request(port, :post, "/mcp",
        body:
          mcp_body("tools/call", %{
            "name" => "get_crate_info",
            "arguments" => %{"name" => "demo"}
          }),
        headers: headers
      )

    assert call.status == 200
    assert call.json["result"]["resultType"] == "complete"
  end

  test "missing scope returns 403 insufficient_scope", %{
    clerk: clerk,
    router_opts: router_opts
  } do
    port = start_router(Keyword.put(router_opts, :required_scopes, ["admin"]))
    token = ClerkMock.token(clerk, %{"scope" => "profile"})

    response =
      request(port, :post, "/mcp",
        body: mcp_body("ping"),
        headers: [{"content-type", "application/json"}, {"authorization", "Bearer #{token}"}]
      )

    assert response.status == 403
    assert response.headers["www-authenticate"] =~ ~s(error="insufficient_scope")
    assert response.json["error"] == "insufficient_scope"
  end

  test "notifications return 202 and malformed JSON returns 400", %{
    port: port,
    clerk: clerk
  } do
    notification = %{"jsonrpc" => "2.0", "method" => "notifications/initialized"}

    response =
      request(port, :post, "/mcp", body: notification, headers: auth_headers(clerk))

    assert response.status == 202
    assert response.body == ""

    parse_error =
      request(port, :post, "/mcp", body: "{bad", headers: auth_headers(clerk))

    assert parse_error.status == 400
    assert parse_error.json["error"]["code"] == -32700
  end

  test "protocol header mismatches and unsupported versions are rejected", %{
    port: port,
    clerk: clerk
  } do
    unsupported =
      request(port, :post, "/mcp",
        body: mcp_body("tools/list", %{}),
        headers: auth_headers(clerk, [{"mcp-protocol-version", "1999-01-01"}])
      )

    assert unsupported.status == 400
    assert unsupported.json["error"]["code"] == -32022

    mismatch =
      request(port, :post, "/mcp",
        body:
          mcp_body("initialize", %{
            "protocolVersion" => "2025-06-18",
            "capabilities" => %{},
            "clientInfo" => %{"name" => "t", "version" => "1"}
          }),
        headers: auth_headers(clerk, [{"mcp-protocol-version", "2025-11-25"}])
      )

    assert mismatch.status == 400
    assert mismatch.json["error"]["code"] == -32020
  end

  test "metadata endpoints expose protected resource and relay authorization server metadata", %{
    port: port,
    clerk: clerk
  } do
    for path <- [
          "/.well-known/oauth-protected-resource",
          "/.well-known/oauth-protected-resource/mcp"
        ] do
      response = request(port, :get, path)
      assert response.status == 200
      assert response.headers["access-control-allow-origin"] == "*"
      assert response.json["resource"] == @resource_url
      assert response.json["authorization_servers"] == [clerk.issuer]
      assert response.json["bearer_methods_supported"] == ["header"]
      assert response.json["scopes_supported"] == ["email", "profile"]
    end

    options = request(port, :options, "/.well-known/oauth-protected-resource/mcp")
    assert options.status == 204
    assert options.headers["access-control-allow-methods"] == "GET, OPTIONS"

    metadata = request(port, :get, "/.well-known/oauth-authorization-server")
    assert metadata.status == 200
    assert metadata.json["registration_endpoint"] =~ "/oauth/register"
  end

  test "metadata endpoints require origin secret when not loopback", %{port: port} do
    response =
      request(port, :get, "/.well-known/oauth-protected-resource",
        origin_header: false,
        headers: [{"fly-client-ip", "104.16.1.1"}]
      )

    assert response.status == 403
  end

  test "method and path handling", %{port: port, clerk: clerk} do
    get_mcp = request(port, :get, "/mcp", headers: auth_headers(clerk))
    assert get_mcp.status == 405
    assert get_mcp.headers["allow"] == "POST"

    other = request(port, :get, "/other", headers: auth_headers(clerk))
    assert other.status == 404

    wrong_type =
      request(port, :post, "/mcp",
        body: mcp_body("ping"),
        headers: [
          {"content-type", "text/plain"},
          {"authorization", "Bearer #{ClerkMock.token(clerk)}"}
        ]
      )

    assert wrong_type.status == 415
  end

  test "without clerk config, loopback is allowed for local development" do
    mock = MockUpstream.start()
    server = MCP.Server.with_client(MockUpstream.client(mock))
    port = start_router(server: server, origin_secret: @origin_secret, allowed_hosts: nil, clerk: nil)

    response =
      request(port, :post, "/mcp",
        body: mcp_body("ping"),
        headers: [{"content-type", "application/json"}]
      )

    assert response.status == 200

    metadata = request(port, :get, "/.well-known/oauth-protected-resource")
    assert metadata.status == 503
  end
end
