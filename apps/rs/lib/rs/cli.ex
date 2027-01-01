defmodule Rs.CLI do
  @moduledoc """
  Command-line entry point for the rs MCP server.

  Without arguments the server speaks MCP over stdio. With `--http [PORT]` it
  serves Streamable HTTP on `/mcp` (default port 3000, default host
  `127.0.0.1`).
  """

  alias Rs.{HTTP, Stdio}

  @version Mix.Project.config()[:version] || "0.1.0"

  @doc """
  Entry point for the escript and `mix rs`.
  """
  @spec main([String.t()]) :: no_return() | :ok
  def main(args) do
    case parse_args(args) do
      {:ok, opts} ->
        run(opts)

      :help ->
        IO.puts(usage())
        :ok

      :version ->
        IO.puts("rs #{version()}")
        :ok

      {:error, message} ->
        IO.puts(:stderr, "error: #{message}\n")
        IO.puts(:stderr, usage())
        System.halt(2)
    end
  end

  @doc false
  def run(opts) do
    case Keyword.get(opts, :http) do
      nil ->
        Stdio.run(server: server())

      port ->
        host = Keyword.get(opts, :host, "127.0.0.1")

        case HTTP.start_link(port: port, host: host) do
          {:ok, _pid} ->
            IO.puts(:stderr, "MCP Streamable HTTP endpoint: http://#{host}:#{port}/mcp")
            Process.sleep(:infinity)

          {:error, reason} ->
            IO.puts(:stderr, "failed to bind HTTP server to #{host}:#{port}: #{inspect(reason)}")
            System.halt(1)
        end
    end
  end

  @doc """
  Parses command-line arguments.

  Supports `--http [PORT]`, `--host ADDRESS`, `--help`, and `--version`.
  """
  @spec parse_args([String.t()]) :: {:ok, keyword()} | {:error, String.t()} | :help | :version
  def parse_args(args), do: parse_args(args, [])

  defp parse_args([], acc), do: {:ok, Enum.reverse(acc)}
  defp parse_args(["--help" | _], _acc), do: :help
  defp parse_args(["-h" | _], _acc), do: :help
  defp parse_args(["--version" | _], _acc), do: :version
  defp parse_args(["-V" | _], _acc), do: :version

  defp parse_args(["--http=" <> port | rest], acc) do
    with {:ok, parsed} <- parse_port(port) do
      parse_args(rest, [{:http, parsed} | acc])
    end
  end

  defp parse_args(["--http", "--" <> _ = next | rest], acc) do
    parse_args([next | rest], [{:http, 3000} | acc])
  end

  defp parse_args(["--http", value | rest], acc) do
    case parse_port(value) do
      {:ok, port} -> parse_args(rest, [{:http, port} | acc])
      {:error, _} = error -> error
    end
  end

  defp parse_args(["--http"], acc), do: parse_args([], [{:http, 3000} | acc])

  defp parse_args(["--host=" <> host | rest], acc) do
    with {:ok, parsed} <- parse_host(host) do
      parse_args(rest, [{:host, parsed} | acc])
    end
  end

  defp parse_args(["--host", value | rest], acc) do
    with {:ok, host} <- parse_host(value) do
      parse_args(rest, [{:host, host} | acc])
    end
  end

  defp parse_args([other | _rest], _acc), do: {:error, "unexpected argument '#{other}'"}

  defp parse_port(value) do
    case Integer.parse(value) do
      {port, ""} when port >= 0 and port <= 65_535 -> {:ok, port}
      _ -> {:error, "invalid port '#{value}'"}
    end
  end

  defp parse_host(value) do
    case :inet.parse_address(String.to_charlist(value)) do
      {:ok, ip} -> {:ok, ip}
      {:error, _} -> {:error, "invalid host '#{value}'"}
    end
  end

  defp server do
    Application.get_env(:rs, :mcp_server) || Rs.MCP.Server.new()
  end

  @doc false
  def version, do: @version

  @doc false
  def usage do
    """
    MCP server for crates.io and docs.rs

    Usage: rs [OPTIONS]

    Options:
          --http [<PORT>]  Serve MCP over Streamable HTTP on an optional port (default: 3000) instead of stdio
          --host <HOST>    IP address to bind when serving over HTTP [default: 127.0.0.1]
      -h, --help           Print help
      -V, --version        Print version
    """
  end
end
