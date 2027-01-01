defmodule Rs.RegistryClientTest do
  use ExUnit.Case, async: true

  alias Rs.{Error, RegistryClient}
  alias Rs.TestSupport.MockUpstream

  setup do
    mock = MockUpstream.start()
    {:ok, mock: mock, client: MockUpstream.client(mock)}
  end

  test "searches crates and encodes query", %{client: client} do
    assert {:ok, output} = RegistryClient.search_crates(client, "http client", 5)
    assert output.query == "http client"
    assert output.limit == 5
    assert output.returned == 1
    assert hd(output.crates).name == "reqwest"
  end

  test "rejects invalid search inputs", %{client: client} do
    assert {:error, %Error{kind: :invalid_input}} =
             RegistryClient.search_crates(client, "  ", 10)

    assert {:error, %Error{kind: :invalid_input}} =
             RegistryClient.search_crates(client, "serde", 0)

    assert {:error, %Error{kind: :invalid_input}} =
             RegistryClient.search_crates(client, "serde", 101)
  end

  test "gets crate info", %{client: client} do
    assert {:ok, info} = RegistryClient.get_crate_info(client, "demo")
    assert info.name == "demo"
    assert info.version == "1.2.3"
    assert info.license == "MIT"
    assert info.keywords == ["demo", "testing"]
    assert info.categories == ["testing"]
    assert info.recent_downloads == 56
    assert String.ends_with?(info.docs_rs_url, "/demo/1.2.3")
  end

  test "follows redirects", %{client: client} do
    assert {:ok, info} = RegistryClient.get_crate_info(client, "redirected")
    assert info.name == "demo"
  end

  test "maps not found, api errors, and decode errors", %{client: client} do
    assert {:error, %Error{kind: :crate_not_found, message: message}} =
             RegistryClient.get_crate_info(client, "missing")

    assert message == "crate 'missing' was not found on crates.io"

    assert {:error, %Error{kind: :api, details: %{service: "crates.io", status: 500}}} =
             RegistryClient.get_crate_info(client, "broken")

    assert {:error, %Error{kind: :decode, details: %{service: "crates.io"}}} =
             RegistryClient.get_crate_info(client, "invalid")
  end

  test "rejects invalid crate names and versions", %{client: client} do
    assert {:error, %Error{kind: :invalid_input}} = RegistryClient.get_crate_info(client, "")
    assert {:error, %Error{kind: :invalid_input}} = RegistryClient.get_crate_info(client, "../etc")

    assert {:error, %Error{kind: :invalid_input}} =
             RegistryClient.get_crate_dependencies(client, "demo", "bad version")

    assert {:error, %Error{kind: :version_not_found}} =
             RegistryClient.get_crate_dependencies(client, "demo", "9.9.9")
  end

  test "lists versions with limit", %{client: client} do
    assert {:ok, output} = RegistryClient.get_crate_versions(client, "demo", 1)
    assert output.name == "demo"
    assert output.total_versions == 2
    assert output.returned == 1
    assert hd(output.versions).num == "1.2.3"

    assert {:error, %Error{kind: :invalid_input}} =
             RegistryClient.get_crate_versions(client, "demo", 0)
  end

  test "resolves dependencies for latest and explicit version", %{client: client} do
    assert {:ok, latest} = RegistryClient.get_crate_dependencies(client, "demo")
    assert latest.version == "1.2.3"
    assert latest.total_dependencies == 1
    dependency = hd(latest.dependencies)
    assert dependency.name == "serde"
    assert dependency.kind == "normal"
    assert dependency.features == ["derive"]

    assert {:ok, explicit} = RegistryClient.get_crate_dependencies(client, "demo", "1.2.3")
    assert explicit.version == "1.2.3"
  end

  test "gets documentation links and availability", %{client: client} do
    assert {:ok, docs} = RegistryClient.get_crate_documentation(client, "demo")
    assert docs.version == "1.2.3"
    assert docs.docs_rs_available
    assert String.ends_with?(docs.docs_rs_url, "/demo/1.2.3")
    assert String.ends_with?(docs.docs_rs_crate_page_url, "/crate/demo/1.2.3")
    assert docs.custom_documentation == "https://example.com/custom-docs"

    assert {:ok, not_built} = RegistryClient.get_crate_documentation(client, "demo", "1.2.2")
    refute not_built.docs_rs_available
    assert not_built.version == "1.2.2"
  end

  test "gets docs content live and truncates", %{client: client} do
    assert {:ok, docs} = RegistryClient.get_crate_docs(client, "demo", nil, nil, 1000)
    assert docs.version == "1.2.3"
    assert docs.page == "index.html"
    refute docs.truncated
    assert docs.content =~ "Demo docs"
    assert docs.content =~ "Live docs for demo."
    refute docs.content =~ "Navigation noise"
    refute docs.content =~ "<h1>"

    assert {:ok, short} = RegistryClient.get_crate_docs(client, "demo", nil, nil, 4)
    assert short.truncated
    assert String.length(short.content) == 4

    assert {:error, %Error{kind: :docs_not_found}} =
             RegistryClient.get_crate_docs(client, "demo", nil, "missing.html", 1000)

    assert {:error, %Error{kind: :invalid_input}} =
             RegistryClient.get_crate_docs(client, "demo", nil, "../etc/passwd", 1000)

    assert {:error, %Error{kind: :invalid_input}} =
             RegistryClient.get_crate_docs(client, "demo", nil, "/index.html", 1000)

    assert {:error, %Error{kind: :invalid_input}} =
             RegistryClient.get_crate_docs(client, "demo", nil, nil, 0)
  end

  test "gets readme as plain text and truncates", %{client: client} do
    assert {:ok, readme} = RegistryClient.get_crate_readme(client, "demo")
    assert readme.version == "1.2.3"
    refute readme.truncated
    assert readme.content =~ "Demo & Co"
    assert readme.content =~ "Hello world"
    refute readme.content =~ "<h1>"

    assert {:ok, short} = RegistryClient.get_crate_readme(client, "demo", nil, 4)
    assert short.truncated
    assert String.length(short.content) == 4

    assert {:error, %Error{kind: :invalid_input}} =
             RegistryClient.get_crate_readme(client, "demo", nil, 0)
  end

  test "constructs client with invalid base urls" do
    assert {:error, %Error{kind: :invalid_input}} =
             RegistryClient.with_base_urls("not a url", "https://docs.rs")

    assert {:error, %Error{kind: :invalid_input}} =
             RegistryClient.with_base_urls("https://crates.io", "not a url")
  end
end
