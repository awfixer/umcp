defmodule Umcp.MixProject do
  use Mix.Project

  def project do
    [
      apps_path: "apps",
      version: "0.1.0",
      start_permanent: Mix.env() == :prod,
      releases: releases(),
      deps: deps()
    ]
  end

  # Dependencies listed here are available only for this
  # project and cannot be accessed from applications inside
  # the apps folder.
  #
  # Run "mix help deps" for examples and options.
  defp releases do
    [
      rs: [
        version: "0.1.0",
        applications: [rs: :permanent]
      ],
      ex: [
        version: "0.1.0",
        applications: [ex: :permanent]
      ]
    ]
  end

  defp deps do
    []
  end
end
