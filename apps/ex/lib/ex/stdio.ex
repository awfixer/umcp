defmodule Ex.Stdio do
  @moduledoc """
  Newline-delimited JSON-RPC transport over stdio, matching the MCP stdio
  transport.
  """

  alias Ex.MCP

  @doc """
  Runs the stdio loop until the input device reaches EOF.

  Options:

    * `:server` - `%Ex.MCP.Server{}` to dispatch to.
    * `:device_in` / `:device_out` - devices (default `:stdio`).
  """
  @spec run(keyword()) :: :ok
  def run(opts \\ []) do
    server = Keyword.get(opts, :server) || Application.get_env(:ex, :mcp_server) || Ex.MCP.Server.new()
    device_in = Keyword.get(opts, :device_in, :stdio)
    device_out = Keyword.get(opts, :device_out, :stdio)

    loop(server, device_in, device_out, "2025-11-25")
  end

  defp loop(server, device_in, device_out, protocol_version) do
    case IO.binread(device_in, :line) do
      :eof ->
        :ok

      {:error, _reason} ->
        :ok

      line when is_binary(line) ->
        trimmed = String.trim(line)

        if trimmed == "" do
          loop(server, device_in, device_out, protocol_version)
        else
          {device_out, protocol_version} =
            handle_line(server, trimmed, device_out, protocol_version)

          loop(server, device_in, device_out, protocol_version)
        end
    end
  end

  defp handle_line(server, line, device_out, protocol_version) do
    ctx = %{protocol_version: protocol_version, transport: :stdio}

    case MCP.Server.handle_raw(server, line, ctx) do
      {:ok, nil} ->
        {device_out, protocol_version}

      {:ok, response} ->
        write_response(device_out, response)
        {device_out, maybe_update_version(response, protocol_version)}

      {:parse_error, error} ->
        write_response(device_out, error)
        {device_out, protocol_version}
    end
  end

  defp maybe_update_version(%{"result" => %{"protocolVersion" => version}}, _current)
       when is_binary(version),
       do: version

  defp maybe_update_version(_response, current), do: current

  defp write_response(device_out, response) do
    IO.write(device_out, [Jason.encode!(response), "\n"])
  end
end
