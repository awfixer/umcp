defmodule Mix.Tasks.Rs do
  @shortdoc "Run the rs MCP server (stdio by default, or --http)"
  @moduledoc """
  Runs the rs MCP server.

      mix rs
      mix rs --http 3000 --host 127.0.0.1
  """

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    case Rs.CLI.parse_args(args) do
      :help ->
        IO.puts(Rs.CLI.usage())

      :version ->
        IO.puts("rs #{Rs.CLI.version()}")

      {:ok, opts} ->
        Rs.CLI.run(opts)

      {:error, message} ->
        Mix.raise("#{message}\n\n#{Rs.CLI.usage()}")
    end
  end
end
