defmodule Clerk.MixProject do
  use Mix.Project

  def project do
    [
      app: :clerk,
      version: "2.0.0",
      elixir: "~> 1.14",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps(),
      description: description(),
      package: package(),
      name: "Clerk SDK"
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp description do
    "Client SDK and MCP OAuth helpers for Clerk (https://clerk.com)."
  end

  defp package do
    [
      name: "clerk",
      files: ~w(lib .formatter.exs mix.exs README* LICENSE*),
      licenses: ["MIT"],
      links: %{"GitHub" => "https://github.com/nathanjohnson320/clerk_elixir"}
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:logger, :crypto]
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      {:finch, "~> 0.25"},
      {:jason, "~> 1.4"},
      {:joken, "~> 2.8"},
      {:jose, "~> 1.11"},
      {:multipart, "~> 0.4"},
      {:plug, "~> 1.21"},
      {:bandit, "~> 1.16", only: :test}
    ]
  end
end
