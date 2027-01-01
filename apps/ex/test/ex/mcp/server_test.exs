defmodule Ex.MCP.ServerTest do
  use ExUnit.Case, async: true

  alias Ex.{MCP.Server, MCP.Tools}
  alias Ex.TestSupport.MockUpstream

  @expected_tools [
    "search_packages",
    "get_package_info",
    "get_package_versions",
    "get_package_dependencies",
    "get_package_documentation",
    "get_package_readme",
    "get_package_docs"
  ]

  setup do
    mock = MockUpstream.start()
    server = Server.with_client(MockUpstream.client(mock))
    {:ok, server: server, mock: mock}
  end

  defp request(server, method, params), do: request(server, method, params, %{})

  defp request(server, method, params, ctx) do
    Server.handle_message(
      server,
      %{"jsonrpc" => "2.0", "id" => 1, "method" => method, "params" => params},
      ctx
    )
  end

  test "exposes all tools with schemas and server info", %{server: server} do
    tools = Tools.all()
    assert length(tools) == length(@expected_tools)

    for expected <- @expected_tools do
      tool = Enum.find(tools, &(&1["name"] == expected))
      assert tool, "expected tool #{expected}"
      assert is_binary(tool["description"])
      assert is_map(tool["outputSchema"])
      assert tool["inputSchema"]["type"] == "object"
    end

    response = request(server, "initialize", %{"protocolVersion" => "2025-06-18"})
    result = response["result"]
    assert result["serverInfo"]["name"] == "ex"
    assert result["serverInfo"]["version"] == "0.1.0"
    assert is_map(result["capabilities"]["tools"])
    assert is_binary(result["instructions"])
    assert result["protocolVersion"] == "2025-06-18"
  end

  test "negotiates initialize versions to the newest initialize-capable version", %{server: server} do
    for version <- ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"] do
      assert request(server, "initialize", %{"protocolVersion" => version})["result"][
               "protocolVersion"
             ] == version
    end

    assert request(server, "initialize", %{"protocolVersion" => "2026-07-28"})["result"][
             "protocolVersion"
           ] == "2025-11-25"
  end

  test "server/discover returns modern discovery metadata", %{server: server} do
    response = request(server, "server/discover", %{})
    result = response["result"]
    assert result["resultType"] == "complete"
    assert "2026-07-28" in result["supportedVersions"]
    assert result["ttlMs"] == 0
    assert result["cacheScope"] == "private"
    assert result["_meta"]["io.modelcontextprotocol/serverInfo"]["name"] == "ex"
    assert is_map(result["capabilities"]["tools"])
  end

  test "tools/list returns schemas and modern shape when negotiated", %{server: server} do
    legacy = request(server, "tools/list", %{})
    assert length(legacy["result"]["tools"]) == length(@expected_tools)
    refute Map.has_key?(legacy["result"], "resultType")

    modern = request(server, "tools/list", %{}, %{protocol_version: "2026-07-28"})
    assert modern["result"]["resultType"] == "complete"
    assert modern["result"]["ttlMs"] == 0
    assert modern["result"]["cacheScope"] == "private"
  end

  test "tool calls return structured results", %{server: server} do
    search =
      Server.handle_message(server, %{
        "jsonrpc" => "2.0",
        "id" => 1,
        "method" => "tools/call",
        "params" => %{"name" => "search_packages", "arguments" => %{"query" => "jason", "limit" => 5}}
      })

    assert search["result"]["isError"] == false
    assert search["result"]["structuredContent"]["returned"] == 1
    assert is_binary(hd(search["result"]["content"])["text"])

    info = Server.call_tool(server, "get_package_info", %{"name" => "jason"})
    assert info["structuredContent"]["name"] == "jason"

    versions =
      Server.call_tool(server, "get_package_versions", %{"name" => "jason", "limit" => 1})

    assert versions["structuredContent"]["returned"] == 1

    dependencies =
      Server.call_tool(server, "get_package_dependencies", %{"name" => "jason"})

    assert dependencies["structuredContent"]["total_dependencies"] == 2

    documentation =
      Server.call_tool(server, "get_package_documentation", %{"name" => "jason"})

    assert documentation["structuredContent"]["docs_available"]

    readme = Server.call_tool(server, "get_package_readme", %{"name" => "jason"})
    assert readme["structuredContent"]["content"] =~ "Hello world"

    docs = Server.call_tool(server, "get_package_docs", %{"name" => "jason"})
    assert docs["structuredContent"]["content"] =~ "Hello world"
  end

  test "modern tool call results carry resultType", %{server: server} do
    result =
      Server.call_tool(server, "get_package_info", %{"name" => "jason"}, %{
        protocol_version: "2026-07-28"
      })

    assert result["resultType"] == "complete"
  end

  test "tool calls validate limits and propagate errors", %{server: server} do
    error =
      Server.call_tool(server, "search_packages", %{"query" => "jason", "limit" => 0})

    assert error["isError"] == true
    assert hd(error["content"])["text"] =~ "limit must be between 1 and 100"

    error =
      Server.call_tool(server, "get_package_versions", %{"name" => "jason", "limit" => 101})

    assert error["isError"] == true
    assert hd(error["content"])["text"] =~ "limit must be between 1 and 100"

    error =
      Server.call_tool(server, "get_package_readme", %{"name" => "jason", "max_chars" => 0})

    assert error["isError"] == true
    assert hd(error["content"])["text"] =~ "max_chars must be between 1 and 200000"

    error = Server.call_tool(server, "get_package_info", %{"name" => "missing"})
    assert error["isError"] == true
    assert hd(error["content"])["text"] =~ "not found"
  end

  test "invalid params and unknown methods produce JSON-RPC errors", %{server: server} do
    missing = request(server, "tools/call", %{"name" => "get_package_info", "arguments" => %{}})
    assert missing["error"]["code"] == -32602

    unknown_tool =
      request(server, "tools/call", %{"name" => "nope", "arguments" => %{}})

    assert unknown_tool["error"]["code"] == -32602
    assert unknown_tool["error"]["message"] == "tool not found"

    unknown_method = request(server, "does/not/exist", %{})
    assert unknown_method["error"]["code"] == -32601

    bad_limit =
      request(server, "tools/call", %{
        "name" => "search_packages",
        "arguments" => %{"query" => "jason", "limit" => "5"}
      })

    assert bad_limit["error"]["code"] == -32602
  end

  test "notifications and batches", %{server: server} do
    notification = %{
      "jsonrpc" => "2.0",
      "method" => "notifications/initialized"
    }

    assert Server.handle_message(server, notification) == nil

    batch = [
      %{"jsonrpc" => "2.0", "id" => 1, "method" => "ping", "params" => %{}},
      notification,
      %{"jsonrpc" => "2.0", "id" => 2, "method" => "tools/list", "params" => %{}}
    ]

    responses = Server.handle_message(server, batch)
    assert length(responses) == 2
    assert Enum.map(responses, & &1["id"]) == [1, 2]

    assert Server.handle_message(server, [])["error"]["code"] == -32600
    assert Server.handle_raw(server, "{not json") |> elem(0) == :parse_error
  end

  test "ping is legacy-only and modern ping is method-not-found", %{server: server} do
    assert request(server, "ping", %{})["result"] == %{}
    assert request(server, "ping", %{}, %{protocol_version: "2026-07-28"})["error"]["code"] == -32601
  end
end
