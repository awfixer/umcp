defmodule Rs.CLITest do
  use ExUnit.Case, async: true

  alias Rs.CLI

  test "parses default, --http with optional port, and --host" do
    assert {:ok, []} = CLI.parse_args([])
    assert {:ok, [http: 3000]} = CLI.parse_args(["--http"])
    assert {:ok, [http: 8080]} = CLI.parse_args(["--http", "8080"])
    assert {:ok, [http: 8080]} = CLI.parse_args(["--http=8080"])
    assert {:ok, [http: 3000, host: {0, 0, 0, 0}]} = CLI.parse_args(["--http", "--host", "0.0.0.0"])
    assert :help = CLI.parse_args(["--help"])
    assert :version = CLI.parse_args(["--version"])
  end

  test "rejects invalid arguments" do
    assert {:error, _} = CLI.parse_args(["--http", "not-a-port"])
    assert {:error, _} = CLI.parse_args(["--host", "not-an-ip"])
    assert {:error, _} = CLI.parse_args(["--bogus"])
    assert {:error, _} = CLI.parse_args(["--http", "70000"])
  end
end
