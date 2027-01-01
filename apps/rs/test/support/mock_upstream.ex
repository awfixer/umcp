defmodule Rs.TestSupport.MockUpstream do
  @moduledoc false

  alias Rs.RegistryClient

  def start do
    Process.flag(:trap_exit, false)
    {:ok, pid} = Bandit.start_link(plug: Rs.TestSupport.MockUpstream.Router, port: 0, ip: {127, 0, 0, 1})
    {:ok, {_ip, port}} = ThousandIsland.listener_info(pid)
    url = "http://127.0.0.1:#{port}"
    %{pid: pid, port: port, url: url}
  end

  def client(mock, opts \\ []) do
    RegistryClient.with_base_urls!(mock.url, mock.url, opts)
  end
end

defmodule Rs.TestSupport.MockUpstream.Router do
  @moduledoc false
  import Plug.Conn

  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    conn = fetch_query_params(conn)

    case {conn.method, conn.request_path} do
      {"GET", "/api/v1/crates"} ->
        search(conn)

      {"GET", "/api/v1/crates/redirected"} ->
        conn
        |> put_resp_header("location", "/api/v1/crates/demo")
        |> send_resp(302, "")

      {"GET", "/api/v1/crates/demo"} ->
        json(conn, 200, crate_json())

      {"GET", "/api/v1/crates/broken"} ->
        json(conn, 500, %{"errors" => [%{"detail" => "boom"}]})

      {"GET", "/api/v1/crates/invalid"} ->
        conn
        |> put_resp_content_type("text/html")
        |> send_resp(200, "not json")

      {"GET", "/api/v1/crates/demo/1.2.3/dependencies"} ->
        json(conn, 200, %{
          "dependencies" => [
            %{
              "crate_id" => "serde",
              "req" => "^1",
              "optional" => false,
              "default_features" => true,
              "features" => ["derive"],
              "target" => nil,
              "kind" => "normal"
            }
          ]
        })

      {"GET", "/api/v1/crates/demo/1.2.3/readme"} ->
        conn
        |> put_resp_content_type("text/html")
        |> send_resp(200, "<h1>Demo &amp; Co</h1><p>Hello <b>world</b></p>")

      {"GET", "/api/v1/crates/" <> _rest} ->
        json(conn, 404, %{"errors" => [%{"detail" => "crate not found"}]})

      {"GET", "/demo/1.2.3"} ->
        send_resp(conn, 200, "docs page")

      {"GET", "/demo/1.2.3/demo/index.html"} ->
        conn
        |> put_resp_content_type("text/html")
        |> send_resp(
          200,
          "<html><body><nav>Navigation noise</nav><main><h1>Demo docs</h1><p>Live docs for <code>demo</code>.</p></main><script>alert(1)</script></body></html>"
        )

      {"GET", "/demo/1.2.3/demo/missing.html"} ->
        send_resp(conn, 404, "not found")

      {"GET", "/explicit-error/demo/1.2.3/demo/index.html"} ->
        conn
        |> put_resp_content_type("text/plain")
        |> send_resp(503, "upstream exploded")

      _ ->
        send_resp(conn, 404, "not found")
    end
  end

  defp search(conn) do
    query = conn.query_params

    valid? =
      query["q"] == "http client" and query["per_page"] == "5" and
        query["sort"] == "relevance"

    if valid? do
      json(conn, 200, %{
        "crates" => [
          %{
            "name" => "reqwest",
            "max_version" => "0.13.6",
            "description" => "HTTP client",
            "downloads" => 100
          }
        ]
      })
    else
      json(conn, 400, %{"errors" => [%{"detail" => "bad query"}]})
    end
  end

  defp crate_json do
    %{
      "crate" => %{
        "name" => "demo",
        "max_version" => "1.2.3",
        "max_stable_version" => "1.2.3",
        "description" => "Demo crate",
        "documentation" => "https://example.com/custom-docs",
        "homepage" => nil,
        "repository" => "https://example.com/repo",
        "downloads" => 1234,
        "recent_downloads" => 56,
        "created_at" => "2024-01-01T00:00:00Z",
        "updated_at" => "2024-02-01T00:00:00Z",
        "keywords" => ["demo", "testing"],
        "categories" => ["testing"]
      },
      "versions" => [
        %{
          "num" => "1.2.3",
          "created_at" => "2024-02-01T00:00:00Z",
          "downloads" => 100,
          "yanked" => false,
          "license" => "MIT",
          "features" => %{"default" => []}
        },
        %{
          "num" => "1.2.2",
          "created_at" => "2024-01-01T00:00:00Z",
          "downloads" => 50,
          "yanked" => true,
          "license" => "MIT",
          "features" => %{}
        }
      ]
    }
  end

  defp json(conn, status, body) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(body))
  end
end

defmodule Rs.TestSupport.ClerkMock do
  @moduledoc false

  alias Rs.Auth

  @key_id "test-key"

  def start(claims \\ %{}) do
    key = JOSE.JWK.generate_key({:rsa, 2048})
    {_, public_raw} = JOSE.JWK.to_public_map(key)
    {_, private_raw} = JOSE.JWK.to_map(key)

    public = stringify(public_raw)
    private = stringify(private_raw)

    jwk =
      public
      |> Map.take(["kty", "n", "e"])
      |> Map.merge(%{"kid" => @key_id, "alg" => "RS256", "use" => "sig"})

    state = %{
      jwk: jwk,
      private: private,
      claims: claims,
      domain: "example.clerk.accounts.dev"
    }

    {:ok, pid} =
      Bandit.start_link(
        plug: {Rs.TestSupport.ClerkMock.Router, state},
        port: 0,
        ip: {127, 0, 0, 1}
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(pid)
    base_url = "http://127.0.0.1:#{port}"

    %{
      pid: pid,
      domain: "127.0.0.1:#{port}",
      issuer: base_url,
      jwks_url: base_url <> "/.well-known/jwks.json",
      auth_config: %{
        domain: "127.0.0.1:#{port}",
        issuer: base_url,
        jwks_url: base_url <> "/.well-known/jwks.json",
        audience: "https://rs.umcp.app/mcp"
      },
      state: state
    }
  end

  def token(mock, claims \\ %{}) do
    now = System.system_time(:second)

    merged =
      Map.merge(
        %{
          "iss" => mock.issuer,
          "aud" => "https://rs.umcp.app/mcp",
          "sub" => "user_test",
          "exp" => now + 3600,
          "iat" => now - 10,
          "nbf" => now - 10,
          "scope" => "profile email"
        },
        Map.merge(mock.state.claims, claims)
      )

    signer = Joken.Signer.create("RS256", mock.state.private, %{"kid" => @key_id})
    {:ok, token, _claims} = Joken.generate_and_sign(%{}, merged, signer)
    token
  end

  def auth_opts(mock, extra \\ []) do
    Keyword.merge(
      [
        clerk: %{
          domain: mock.domain,
          issuer: mock.issuer,
          jwks_url: mock.jwks_url,
          audience: "https://rs.umcp.app/mcp"
        }
      ],
      extra
    )
  end

  def auth_api(mock, extra \\ []) do
    Auth.load(auth_opts(mock, extra))
  end

  defp stringify(map) do
    Map.new(map, fn {key, value} -> {to_string(key), value} end)
  end
end

defmodule Rs.TestSupport.ClerkMock.Router do
  @moduledoc false
  import Plug.Conn

  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, state) do
    case {conn.method, conn.request_path} do
      {"GET", "/.well-known/jwks.json"} ->
        json(conn, 200, %{"keys" => [state.jwk]})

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

        if params["grant_type"] == "authorization_code" and params["code"] == "good-code" and
             params["code_verifier"] == "verifier" and params["client_id"] == "client-1" do
          json(conn, 200, %{"access_token" => "at_123", "token_type" => "Bearer"})
        else
          json(conn, 400, %{"error" => "invalid_grant"})
        end

      {"POST", "/oauth/register"} ->
        {:ok, body, conn} = read_body(conn)
        decoded = Jason.decode!(body)
        json(conn, 201, %{"client_id" => "client-new", "client_name" => decoded["client_name"]})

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
