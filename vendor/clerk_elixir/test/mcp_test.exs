defmodule Clerk.MCPTest do
  use ExUnit.Case, async: true

  alias Clerk.{Config, MCP}

  defp rsa_key do
    key = JOSE.JWK.generate_key({:rsa, 2048})
    {_, public_raw} = JOSE.JWK.to_public_map(key)
    {_, private_raw} = JOSE.JWK.to_map(key)
    stringify = fn map -> Map.new(map, fn {k, v} -> {to_string(k), v} end) end
    public = public_key(stringify.(public_raw))
    private = stringify.(private_raw)
    {public, private}
  end

  defp public_key(map) do
    map
    |> Map.take(["kty", "n", "e"])
    |> Map.merge(%{"kid" => "k1", "alg" => "RS256", "use" => "sig"})
  end

  defp sign(private, claims) do
    signer = Joken.Signer.create("RS256", private, %{"kid" => "k1"})
    {:ok, token, _claims} = Joken.generate_and_sign(%{}, claims, signer)
    token
  end

  defp config do
    %Config{domain: "example.clerk.accounts.dev", issuer: "https://example.clerk.accounts.dev"}
  end

  test "builds RFC 9728 resource metadata URLs" do
    assert MCP.resource_metadata_url("https://rs.umcp.app/mcp") ==
             "https://rs.umcp.app/.well-known/oauth-protected-resource/mcp"

    assert MCP.resource_metadata_url("https://rs.umcp.app") ==
             "https://rs.umcp.app/.well-known/oauth-protected-resource"
  end

  test "generates protected resource metadata" do
    metadata =
      MCP.protected_resource_metadata("https://rs.umcp.app/mcp",
        config: config(),
        scopes_supported: ["email", "profile"]
      )

    assert metadata["resource"] == "https://rs.umcp.app/mcp"
    assert metadata["authorization_servers"] == ["https://example.clerk.accounts.dev"]
    assert metadata["bearer_methods_supported"] == ["header"]
    assert metadata["scopes_supported"] == ["email", "profile"]

    overridden =
      MCP.protected_resource_metadata("https://rs.umcp.app/mcp",
        issuer: "https://issuer.example",
        properties: %{"resource" => "https://evil.example", "resource_name" => "rs"}
      )

    assert overridden["resource"] == "https://rs.umcp.app/mcp"
    assert overridden["resource_name"] == "rs"
  end

  test "builds WWW-Authenticate challenges" do
    assert MCP.www_authenticate("https://rs.umcp.app/.well-known/oauth-protected-resource/mcp") ==
             ~s(Bearer resource_metadata="https://rs.umcp.app/.well-known/oauth-protected-resource/mcp")

    challenge =
      MCP.www_authenticate("https://rs.umcp.app/.well-known/oauth-protected-resource/mcp",
        error: "invalid_token",
        error_description: "Bad token"
      )

    assert challenge =~
             ~s(error="invalid_token", error_description="Bad token", resource_metadata="https://rs.umcp.app/.well-known/oauth-protected-resource/mcp")
  end

  test "extracts bearer tokens" do
    assert {:ok, "abc"} = MCP.bearer_token("Bearer abc")
    assert {:ok, "abc"} = MCP.bearer_token("bearer abc")
    assert :error = MCP.bearer_token("Basic abc")
    assert :error = MCP.bearer_token("Bearer ")
    assert :error = MCP.bearer_token("Bearer a b")
    assert {:ok, "abc"} = MCP.bearer_token(["Bearer abc"])
  end

  test "verifies access tokens with audience validation" do
    {public, private} = rsa_key()
    now = System.system_time(:second)

    token =
      sign(private, %{
        "iss" => "https://example.clerk.accounts.dev",
        "aud" => "https://rs.umcp.app/mcp",
        "sub" => "user_1",
        "scope" => "profile email",
        "exp" => now + 3600,
        "iat" => now - 5,
        "nbf" => now - 5
      })

    opts = [config: config(), jwks: [public], audience: "https://rs.umcp.app/mcp"]
    assert {:ok, %{"sub" => "user_1"}} = MCP.verify_access_token(token, opts)

    assert {:ok, %{"sub" => "user_1"}} =
             MCP.verify_access_token(token, Keyword.put(opts, :required_scopes, ["email"]))

    assert {:error, :invalid_audience} =
             MCP.verify_access_token(
               token,
               Keyword.put(opts, :audience, "https://other.example/mcp")
             )

    assert {:error, {:insufficient_scope, ["admin"]}} =
             MCP.verify_access_token(token, Keyword.put(opts, :required_scopes, ["admin"]))

    assert {:error, :missing_audience} =
             MCP.verify_access_token(token,
               config: config(),
               jwks: [public],
               require_audience: true
             )
  end

  test "rejects expired, wrong-issuer, and tampered tokens" do
    {public, private} = rsa_key()
    now = System.system_time(:second)

    base = %{"iss" => "https://example.clerk.accounts.dev", "sub" => "u", "exp" => now + 3600}
    opts = [config: config(), jwks: [public]]

    expired = sign(private, Map.put(base, "exp", now - 10))
    assert {:error, _} = MCP.verify_access_token(expired, opts)

    wrong_issuer = sign(private, Map.put(base, "iss", "https://evil.example"))
    assert {:error, _} = MCP.verify_access_token(wrong_issuer, opts)

    tampered = sign(private, base) <> "x"
    assert {:error, _} = MCP.verify_access_token(tampered, opts)
  end
end
