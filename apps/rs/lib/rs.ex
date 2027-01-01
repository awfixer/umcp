defmodule Rs do
  @moduledoc """
  `rs` is a Model Context Protocol server for crates.io and docs.rs.

  It exposes tools for searching crates, inspecting crate metadata and
  versions, resolving dependencies, checking docs.rs documentation, and
  reading crate readmes. All upstream data is fetched live per tool call.
  """

  @version "0.1.0"

  def version, do: @version
end
