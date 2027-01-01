defmodule Rs.Client do
  @moduledoc """
  Convenience alias for `Rs.RegistryClient`.
  """

  defdelegate new(opts \\ []), to: Rs.RegistryClient
  defdelegate with_base_urls(crates_io_base, docs_rs_base, opts \\ []), to: Rs.RegistryClient
  defdelegate with_base_urls!(crates_io_base, docs_rs_base, opts \\ []), to: Rs.RegistryClient
  defdelegate search_crates(client, query, limit \\ 10), to: Rs.RegistryClient
  defdelegate get_crate_info(client, name), to: Rs.RegistryClient
  defdelegate get_crate_versions(client, name, limit \\ 20), to: Rs.RegistryClient
  defdelegate get_crate_dependencies(client, name, version \\ nil), to: Rs.RegistryClient
  defdelegate get_crate_documentation(client, name, version \\ nil), to: Rs.RegistryClient
  defdelegate get_crate_readme(client, name, version \\ nil, max_chars \\ 20_000),
    to: Rs.RegistryClient

  defdelegate get_crate_docs(client, name, version \\ nil, page \\ nil, max_chars \\ 20_000),
    to: Rs.RegistryClient
end
