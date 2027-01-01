defmodule Ex.RegistryClientTest do
  use ExUnit.Case, async: true

  alias Ex.{Error, RegistryClient}
  alias Ex.TestSupport.MockUpstream

  setup do
    mock = MockUpstream.start()
    {:ok, mock: mock, client: MockUpstream.client(mock)}
  end

  test "searches packages and encodes query", %{client: client} do
    assert {:ok, output} = RegistryClient.search_packages(client, "jason", 5)
    assert output.query == "jason"
    assert output.limit == 5
    assert output.returned == 1
    package = hd(output.packages)
    assert package.name == "jason"
    assert package.latest_version == "1.5.0-alpha.2"
    assert package.latest_stable_version == "1.4.5"
    assert package.description == "JSON parser"
    assert package.downloads == 1234
  end

  test "rejects invalid search inputs", %{client: client} do
    assert {:error, %Error{kind: :invalid_input}} = RegistryClient.search_packages(client, "  ", 10)
    assert {:error, %Error{kind: :invalid_input}} = RegistryClient.search_packages(client, "jason", 0)

    assert {:error, %Error{kind: :invalid_input}} =
             RegistryClient.search_packages(client, "jason", 101)
  end

  test "gets package info", %{client: client} do
    assert {:ok, info} = RegistryClient.get_package_info(client, "jason")
    assert info.name == "jason"
    assert info.version == "1.4.5"
    assert info.latest_version == "1.5.0-alpha.2"
    assert info.latest_stable_version == "1.4.5"
    assert info.licenses == ["Apache-2.0"]
    assert info.downloads == 1234
    assert info.recent_downloads == 56
    assert info.releases_count == 3
    assert info.repository == "https://github.com/michalmuskala/jason"
    assert info.documentation == "https://example.com/custom-docs"
    assert info.hex_url == "https://hex.pm/packages/jason"
    assert String.ends_with?(info.docs_url, "/jason/1.4.5/")
    assert info.docs_html_url == "https://jason.hexdocs.pm/"
  end

  test "follows redirects", %{client: client} do
    assert {:ok, info} = RegistryClient.get_package_info(client, "redirected")
    assert info.name == "jason"
  end

  test "maps not found, api errors, and decode errors", %{client: client} do
    assert {:error, %Error{kind: :package_not_found, message: message}} =
             RegistryClient.get_package_info(client, "missing")

    assert message == "package 'missing' was not found on hex.pm"

    assert {:error, %Error{kind: :api, details: %{service: "hex.pm", status: 500}}} =
             RegistryClient.get_package_info(client, "broken")

    assert {:error, %Error{kind: :decode, details: %{service: "hex.pm"}}} =
             RegistryClient.get_package_info(client, "invalid")
  end

  test "rejects invalid package names and versions", %{client: client} do
    assert {:error, %Error{kind: :invalid_input}} = RegistryClient.get_package_info(client, "")
    assert {:error, %Error{kind: :invalid_input}} = RegistryClient.get_package_info(client, "../etc")

    assert {:error, %Error{kind: :invalid_input}} =
             RegistryClient.get_package_dependencies(client, "jason", "bad version")

    assert {:error, %Error{kind: :version_not_found}} =
             RegistryClient.get_package_dependencies(client, "jason", "9.9.9")
  end

  test "lists versions with limit and retirement status", %{client: client} do
    assert {:ok, output} = RegistryClient.get_package_versions(client, "jason", 1)
    assert output.name == "jason"
    assert output.total_versions == 3
    assert output.returned == 1
    assert hd(output.versions).version == "1.5.0-alpha.2"

    assert {:ok, all} = RegistryClient.get_package_versions(client, "jason", 3)
    version = Enum.find(all.versions, &(&1.version == "1.4.4"))
    assert version.retired
    assert version.downloads == 150

    assert {:error, %Error{kind: :invalid_input}} =
             RegistryClient.get_package_versions(client, "jason", 0)
  end

  test "resolves dependencies for latest and explicit version", %{client: client} do
    assert {:ok, latest} = RegistryClient.get_package_dependencies(client, "jason")
    assert latest.version == "1.4.5"
    assert latest.total_dependencies == 2
    assert Enum.map(latest.dependencies, & &1.name) == ["decimal", "jason_erl"]
    decimal = hd(latest.dependencies)
    assert decimal.requirement == "~> 1.0 or ~> 2.0"
    assert decimal.optional
    assert decimal.app == "decimal"

    assert {:ok, explicit} = RegistryClient.get_package_dependencies(client, "jason", "1.4.4")
    assert explicit.version == "1.4.4"
    assert explicit.total_dependencies == 0
  end

  test "gets documentation links and availability", %{client: client} do
    assert {:ok, docs} = RegistryClient.get_package_documentation(client, "jason")
    assert docs.version == "1.4.5"
    assert docs.docs_available
    assert String.ends_with?(docs.docs_url, "/jason/1.4.5/")
    assert String.ends_with?(docs.readme_url, "/jason/1.4.5/readme.html")
    assert String.ends_with?(docs.hex_url, "/packages/jason/1.4.5")
    assert docs.custom_documentation == "https://example.com/custom-docs"
    assert docs.repository == "https://github.com/michalmuskala/jason"

    assert {:ok, not_built} = RegistryClient.get_package_documentation(client, "jason", "1.4.4")
    refute not_built.docs_available
    assert not_built.version == "1.4.4"
  end

  test "gets docs content live and truncates", %{client: client} do
    assert {:ok, docs} = RegistryClient.get_package_docs(client, "jason", nil, nil, 1000)
    assert docs.version == "1.4.5"
    assert docs.page == "readme.html"
    refute docs.truncated
    assert docs.content =~ "Hello world & hexdocs."
    refute docs.content =~ "Search documentation"
    refute docs.content =~ "Generated by ExDoc"
    refute docs.content =~ "<p>"

    assert {:ok, module_docs} =
             RegistryClient.get_package_docs(client, "jason", nil, "Jason.html", 1000)

    assert module_docs.content =~ "Jason docs for encode."
    refute module_docs.content =~ "View Source"

    assert {:ok, short} = RegistryClient.get_package_docs(client, "jason", nil, nil, 4)
    assert short.truncated
    assert String.length(short.content) == 4

    assert {:error, %Error{kind: :docs_not_found}} =
             RegistryClient.get_package_docs(client, "jason", nil, "missing.html", 1000)

    assert {:error, %Error{kind: :invalid_input}} =
             RegistryClient.get_package_docs(client, "jason", nil, "../etc/passwd", 1000)

    assert {:error, %Error{kind: :invalid_input}} =
             RegistryClient.get_package_docs(client, "jason", nil, "/readme.html", 1000)

    assert {:error, %Error{kind: :invalid_input}} =
             RegistryClient.get_package_docs(client, "jason", nil, nil, 0)
  end

  test "gets readme as plain text and truncates", %{client: client} do
    assert {:ok, readme} = RegistryClient.get_package_readme(client, "jason")
    assert readme.version == "1.4.5"
    refute readme.truncated
    assert readme.content =~ "Hello world & hexdocs."
    refute readme.content =~ "<h1>"

    assert {:ok, short} = RegistryClient.get_package_readme(client, "jason", nil, 4)
    assert short.truncated
    assert String.length(short.content) == 4

    assert {:error, %Error{kind: :invalid_input}} =
             RegistryClient.get_package_readme(client, "jason", nil, 0)

    assert {:error, %Error{kind: :readme_not_found}} =
             RegistryClient.get_package_readme(client, "jason", "1.4.4")
  end

  test "constructs client with invalid base urls" do
    assert {:error, %Error{kind: :invalid_input}} =
             RegistryClient.with_base_urls("not a url", "https://hexdocs.pm")

    assert {:error, %Error{kind: :invalid_input}} =
             RegistryClient.with_base_urls("https://hex.pm", "not a url")
  end
end
