defmodule Clerk.OAuthTest do
  use ExUnit.Case, async: false

  alias Clerk.OAuth

  defmodule MockRouter do
    import Plug.Conn
    @behaviour Plug

    @impl true
    def init(opts), do: opts

    @impl true
    def call(conn, _opts) do
      case {conn.method, conn.request_path} do
        {"GET", "/.well-known/oauth-authorization-server"} ->
          json(conn, 200, %{
            "issuer" => "https://example.clerk.accounts.dev",
            "authorization_endpoint" => "https://example.clerk.accounts.dev/oauth/authorize",
            "token_endpoint" => "https://example.clerk.accounts.dev/oauth/token",
            "registration_endpoint" => "https://example.clerk.accounts.dev/oauth/register"
          })

        {"POST", "/oauth/token"} ->
          {:ok, body, conn} = read_body(conn)
          params = URI.decode_query(body)

          if params["grant_type"] == "authorization_code" and params["code"] == "good" and
               params["code_verifier"] == "verifier" do
            json(conn, 200, %{"access_token" => "at", "token_type" => "Bearer"})
          else
            json(conn, 400, %{"error" => "invalid_grant"})
          end

        {"POST", "/oauth/register"} ->
          {:ok, body, conn} = read_body(conn)
          decoded = Jason.decode!(body)

          conn
          |> put_resp_content_type("application/json")
          |> send_resp(
            201,
            Jason.encode!(%{"client_id" => "client-123", "client_name" => decoded["client_name"]})
          )

        _ ->
          json(conn, 404, %{"error" => "not found"})
      end
    end

    defp json(conn, status, body) do
      conn
      |> put_resp_content_type("application/json")
      |> send_resp(status, Jason.encode!(body))
    end
  end

  setup do
    start_supervised!({Finch, name: ClerkHTTP})

    spec =
      Supervisor.child_spec(
        {Bandit, plug: MockRouter, port: 0, ip: {127, 0, 0, 1}},
        id: make_ref()
      )

    pid = start_supervised!(spec)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(pid)
    domain = "127.0.0.1:#{port}"
    %{domain: domain}
  end

  test "generates and verifies PKCE verifiers" do
    pkce = OAuth.generate_pkce()
    assert String.length(pkce.code_verifier) >= 43
    assert pkce.code_challenge_method == "S256"
    assert OAuth.code_challenge(pkce.code_verifier) == pkce.code_challenge
    assert OAuth.verify_pkce(pkce.code_verifier, pkce.code_challenge)
    refute OAuth.verify_pkce("wrong", pkce.code_challenge)
    refute OAuth.verify_pkce(pkce.code_verifier, pkce.code_challenge, "unknown")
  end

  test "builds an authorization URL with PKCE and resource", %{domain: domain} do
    pkce = OAuth.generate_pkce()

    assert {:ok, url} =
             OAuth.authorization_url("example.clerk.accounts.dev", %{
               client_id: "client-1",
               redirect_uri: "https://client.example/callback",
               scope: "profile email",
               state: "xyz",
               code_challenge: pkce.code_challenge,
               code_challenge_method: "S256",
               resource: "https://rs.umcp.app/mcp"
             })

    uri = URI.parse(url)
    assert uri.host == "example.clerk.accounts.dev"
    assert uri.path == "/oauth/authorize"
    query = URI.decode_query(uri.query)
    assert query["response_type"] == "code"
    assert query["client_id"] == "client-1"
    assert query["redirect_uri"] == "https://client.example/callback"
    assert query["code_challenge"] == pkce.code_challenge
    assert query["resource"] == "https://rs.umcp.app/mcp"

    assert {:error, {:missing_param, :client_id}} =
             OAuth.authorization_url(domain, %{redirect_uri: "https://client.example/cb"})
  end

  test "fetches authorization server metadata and exchanges codes", %{domain: domain} do
    assert {:ok, metadata} = OAuth.authorization_server_metadata(domain)

    assert metadata["registration_endpoint"] ==
             "https://example.clerk.accounts.dev/oauth/register"

    assert {:ok, tokens} =
             OAuth.exchange_code(domain, %{
               code: "good",
               redirect_uri: "https://client.example/cb",
               client_id: "client-1",
               code_verifier: "verifier"
             })

    assert tokens["access_token"] == "at"

    assert {:error, %{"error" => "invalid_grant"}} =
             OAuth.exchange_code(domain, %{
               code: "bad",
               redirect_uri: "https://client.example/cb",
               client_id: "client-1",
               code_verifier: "verifier"
             })
  end

  test "registers a dynamic client using discovered metadata", %{domain: domain} do
    assert {:ok, client} =
             OAuth.register_client(
               domain,
               %{
                 client_name: "Test MCP Client",
                 redirect_uris: ["https://client.example/cb"]
               },
               registration_endpoint: "http://#{domain}/oauth/register"
             )

    assert client["client_id"] == "client-123"
    assert client["client_name"] == "Test MCP Client"
  end
end
