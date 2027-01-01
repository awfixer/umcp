defmodule Mix.Tasks.Ex do
  @shortdoc "Run the ex MCP server (stdio by default, or --http)"
  @moduledoc """
  Runs the ex MCP server.

      mix ex
      mix ex --http 3000 --host 127.0.0.1
  """

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    case Ex.CLI.parse_args(args) do
      :help ->
        IO.puts(Ex.CLI.usage())

      :version ->
        IO.puts("ex #{Ex.CLI.version()}")

      {:ok, opts} ->
        Ex.CLI.run(opts)

      {:error, message} ->
        Mix.raise("#{message}\n\n#{Ex.CLI.usage()}")
    end
  end
end
