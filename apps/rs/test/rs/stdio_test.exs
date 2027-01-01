defmodule Rs.StdioTest do
  use ExUnit.Case, async: true

  alias Rs.{MCP, Stdio}
  alias Rs.TestSupport.MockUpstream

  test "handles newline-delimited requests, notifications, and parse errors" do
    mock = MockUpstream.start()
    server = MCP.Server.with_client(MockUpstream.client(mock))

    input = [
      Jason.encode!(%{"jsonrpc" => "2.0", "id" => 1, "method" => "initialize", "params" => %{"protocolVersion" => "2025-06-18"}}),
      Jason.encode!(%{"jsonrpc" => "2.0", "method" => "notifications/initialized"}),
      "{not json",
      Jason.encode!(%{"jsonrpc" => "2.0", "id" => 2, "method" => "tools/call", "params" => %{"name" => "get_crate_info", "arguments" => %{"name" => "demo"}}})
    ]

    input_path = Path.join(System.tmp_dir!(), "rs-stdio-in-#{System.unique_integer([:positive])}.jsonl")
    File.write!(input_path, Enum.join(input, "\n") <> "\n")
    on_exit(fn -> File.rm(input_path) end)

    {:ok, output} = StringIO.open("")

    {:ok, input_device} = File.open(input_path, [:read, :binary, :line])

    assert :ok = Stdio.run(server: server, device_in: input_device, device_out: output)

    {_in, text} = StringIO.contents(output)
    lines = text |> String.split("\n", trim: true) |> Enum.map(&Jason.decode!/1)

    assert length(lines) == 3
    assert Enum.at(lines, 0)["result"]["serverInfo"]["name"] == "rs"
    assert Enum.at(lines, 1)["error"]["code"] == -32700
    assert Enum.at(lines, 2)["result"]["structuredContent"]["name"] == "demo"
  end
end
