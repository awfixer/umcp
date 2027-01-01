defmodule Ex.HexClient do
  @moduledoc """
  Convenience alias for `Ex.RegistryClient`.
  """

  defdelegate new(opts \\ []), to: Ex.RegistryClient
  defdelegate with_base_urls(hex_api_base, hexdocs_base, opts \\ []), to: Ex.RegistryClient
  defdelegate with_base_urls!(hex_api_base, hexdocs_base, opts \\ []), to: Ex.RegistryClient
  defdelegate search_packages(client, query, limit \\ 10), to: Ex.RegistryClient
  defdelegate get_package_info(client, name), to: Ex.RegistryClient
  defdelegate get_package_versions(client, name, limit \\ 20), to: Ex.RegistryClient
  defdelegate get_package_dependencies(client, name, version \\ nil), to: Ex.RegistryClient

  defdelegate get_package_documentation(client, name, version \\ nil),
    to: Ex.RegistryClient

  defdelegate get_package_readme(client, name, version \\ nil, max_chars \\ 20_000),
    to: Ex.RegistryClient

  defdelegate get_package_docs(client, name, version \\ nil, page \\ nil, max_chars \\ 20_000),
    to: Ex.RegistryClient
end
