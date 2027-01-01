defmodule Ex do
  @moduledoc """
  `ex` is a Model Context Protocol server for hex.pm and hexdocs.pm.

  It exposes tools for searching Hex packages, inspecting package metadata,
  versions, and dependencies, checking hexdocs documentation, and reading
  package readmes. All upstream data is fetched live per tool call.
  """

  @version "0.1.0"

  def version, do: @version
end
