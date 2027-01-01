import Config

# Runtime configuration: read environment variables at boot so secrets are never
# embedded in build artifacts.

derive_clerk_domain = fn publishable_key ->
  # Clerk publishable keys look like `pk_test_<base64(frontend-api + "$")>`.
  # Decoding them lets deployments configure only CLERK_PUBLISHABLE_KEY.
  with true <- is_binary(publishable_key) and String.starts_with?(publishable_key, "pk_"),
       [_pk, _env, encoded] <- String.split(publishable_key, "_", parts: 3),
       {:ok, decoded} <-
         (case Base.url_decode64(encoded, padding: false) do
            {:ok, value} -> {:ok, value}
            :error -> Base.url_decode64(encoded, padding: true)
          end),
       [host | _] <- String.split(decoded, "$", parts: 2),
       true <- host != "" do
    host
  else
    _ -> nil
  end
end

split_list = fn value ->
  value
  |> String.split(~r/[\s,]+/, trim: true)
  |> Enum.map(&String.trim/1)
  |> Enum.reject(&(&1 == ""))
end

clerk_env = fn ->
  clerk_domain =
    System.get_env("CLERK_DOMAIN") ||
      System.get_env("CLERK_ISSUER") ||
      System.get_env("CLERK_FRONTEND_API") ||
      derive_clerk_domain.(System.get_env("CLERK_PUBLISHABLE_KEY"))

  if is_binary(clerk_domain) and clerk_domain != "" do
    domain =
      clerk_domain
      |> String.trim()
      |> String.trim_trailing("/")
      |> String.replace_prefix("https://", "")
      |> String.replace_prefix("http://", "")

    issuer =
      case System.get_env("CLERK_ISSUER") do
        value when is_binary(value) and value != "" -> value
        _ -> nil
      end

    authorized_parties =
      case System.get_env("CLERK_AUTHORIZED_PARTIES") do
        value when is_binary(value) and value != "" -> split_list.(value)
        _ -> nil
      end

    %{
      domain: domain,
      secret_key: System.get_env("CLERK_SECRET_KEY"),
      issuer: issuer,
      authorized_parties: authorized_parties
    }
  else
    nil
  end
end

app_env = fn prefix, default_hosts, default_resource ->
  port_env = System.get_env("#{prefix}_HTTP_PORT") || System.get_env("PORT")

  host =
    System.get_env("#{prefix}_HOST") ||
      if(config_env() == :prod, do: "0.0.0.0", else: "127.0.0.1")

  http_config =
    if is_binary(port_env) and port_env != "" do
      %{
        start_http: true,
        http_port: String.to_integer(port_env),
        http_host: host
      }
    else
      %{}
    end

  origin_secret =
    System.get_env("#{prefix}_ORIGIN_SECRET") ||
      if(prefix == "RS", do: System.get_env("MCPRS_ORIGIN_SECRET"))

  origin_config =
    if is_binary(origin_secret) and origin_secret != "" do
      %{origin_secret: origin_secret}
    else
      %{}
    end

  resource_url = System.get_env("#{prefix}_RESOURCE_URL") || default_resource
  clerk = clerk_env.()

  clerk_config =
    if clerk != nil do
      required_scopes =
        case System.get_env("#{prefix}_REQUIRED_SCOPES") do
          value when is_binary(value) and value != "" -> split_list.(value)
          _ -> []
        end

      scopes_supported =
        case System.get_env("#{prefix}_SCOPES_SUPPORTED") do
          value when is_binary(value) and value != "" -> split_list.(value)
          _ -> ["email", "profile"]
        end

      %{
        clerk: Map.put(clerk, :audience, resource_url),
        resource_url: resource_url,
        required_scopes: required_scopes,
        scopes_supported: scopes_supported
      }
    else
      %{resource_url: resource_url}
    end

  allowed_hosts =
    case System.get_env("#{prefix}_ALLOWED_HOSTS") do
      value when is_binary(value) and value != "" ->
        split_list.(value)

      _ ->
        if config_env() == :prod, do: default_hosts
    end

  overrides = Map.merge(http_config, origin_config) |> Map.merge(clerk_config)
  Map.put(overrides, :allowed_hosts, allowed_hosts) |> Map.to_list()
end

if config_env() == :test do
  config :logger, level: :warning
end

if config_env() != :test do
  config :rs,
         app_env.(
           "RS",
           ["localhost", "127.0.0.1", "::1", "api.rs.umcp.app", "rs.umcp.app"],
           "https://rs.umcp.app/mcp"
         )

  config :ex,
         app_env.(
           "EX",
           ["localhost", "127.0.0.1", "::1", "api.ex.umcp.app", "ex.umcp.app"],
           "https://ex.umcp.app/mcp"
         )
end
