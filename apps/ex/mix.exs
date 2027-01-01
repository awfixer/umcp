defmodule Ex.MixProject do
  use Mix.Project

  def project do
    [
      app: :ex,
      version: "0.1.0",
      build_path: "../../_build",
      config_path: "../../config/config.exs",
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps(),
      escript: escript(),
      description: "MCP server for hex.pm and hexdocs.pm",
      package: package()
    ]
  end

  def application do
    [
      extra_applications: [:logger, :crypto],
      mod: {Ex.Application, []}
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp escript do
    [main_module: Ex.CLI, name: "ex"]
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{"GitHub" => "https://github.com/awfixer/umcp"}
    ]
  end

  defp deps do
    [
      {:bandit, "~> 1.16"},
      {:clerk, path: "../../vendor/clerk_elixir"},
      {:finch, "~> 0.25"},
      {:jason, "~> 1.4"},
      {:joken, "~> 2.8"},
      {:jose, "~> 1.11"},
      {:plug, "~> 1.21"},
      {:telemetry, "~> 1.4"}
    ]
  end
end
