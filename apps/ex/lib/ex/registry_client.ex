defmodule Ex.RegistryClient do
  @moduledoc """
  HTTP client for the hex.pm API and hexdocs.pm documentation pages.

  All upstream data is fetched live per call. Responses are returned as maps
  with atom keys that serialize directly to the documented JSON shapes.
  """

  alias Ex.{Error, Html}

  @default_hex_api_url "https://hex.pm"
  @default_hexdocs_url "https://hexdocs.pm"
  @user_agent "ex/0.1.0"
  @max_package_name_len 64
  @max_version_len 128
  @max_query_len 512
  @max_docs_page_len 512
  @max_content_chars 200_000
  @default_receive_timeout 30_000
  @max_redirects 10

  defstruct [
    :hex_api_base,
    :hexdocs_base,
    finch: Ex.Finch,
    user_agent: @user_agent,
    receive_timeout: @default_receive_timeout
  ]

  @type t :: %__MODULE__{
          hex_api_base: String.t(),
          hexdocs_base: String.t(),
          finch: atom(),
          user_agent: String.t(),
          receive_timeout: pos_integer()
        }

  @doc """
  Create a client using the public hex.pm and hexdocs.pm endpoints.
  """
  @spec new(keyword()) :: {:ok, t()} | {:error, Error.t()}
  def new(opts \\ []) do
    api = Keyword.get(opts, :hex_api_base, @default_hex_api_url)
    docs = Keyword.get(opts, :hexdocs_base, @default_hexdocs_url)
    with_base_urls(api, docs, opts)
  end

  @doc """
  Create a client with custom service base URLs (useful for tests and proxies).
  """
  @spec with_base_urls(String.t(), String.t(), keyword()) :: {:ok, t()} | {:error, Error.t()}
  def with_base_urls(hex_api_base, hexdocs_base, opts \\ []) do
    with {:ok, api} <- validate_base_url(hex_api_base, "hex.pm"),
         {:ok, docs} <- validate_base_url(hexdocs_base, "hexdocs.pm") do
      {:ok,
       %__MODULE__{
         hex_api_base: api,
         hexdocs_base: docs,
         finch: Keyword.get(opts, :finch, Ex.Finch),
         user_agent: Keyword.get(opts, :user_agent, @user_agent),
         receive_timeout: Keyword.get(opts, :receive_timeout, @default_receive_timeout)
       }}
    end
  end

  @doc """
  Create a client with custom base URLs, raising on invalid configuration.
  """
  @spec with_base_urls!(String.t(), String.t(), keyword()) :: t()
  def with_base_urls!(hex_api_base, hexdocs_base, opts \\ []) do
    case with_base_urls(hex_api_base, hexdocs_base, opts) do
      {:ok, client} -> client
      {:error, error} -> raise error
    end
  end

  @doc """
  Search for packages on hex.pm by name or keyword.
  """
  @spec search_packages(t(), String.t(), pos_integer()) :: {:ok, map()} | {:error, Error.t()}
  def search_packages(%__MODULE__{} = client, query, limit \\ 10) do
    query = String.trim(to_string(query))

    cond do
      query == "" ->
        {:error, Error.invalid_input("search query cannot be empty")}

      String.length(query) > @max_query_len ->
        {:error, Error.invalid_input("search query cannot exceed #{@max_query_len} characters")}

      not valid_limit?(limit, 100) ->
        {:error, Error.invalid_input("limit must be between 1 and 100")}

      true ->
        url = build_url(client.hex_api_base, ["api", "packages"], %{"search" => query})

        not_found = fn -> Error.api("hex.pm", 404, "search endpoint not found") end

        with {:ok, body} <- get_json(client, url, "hex.pm", not_found),
             {:ok, items} <- decode_search(body) do
          packages = Enum.take(items, limit)

          {:ok,
           %{
             query: query,
             limit: limit,
             returned: length(packages),
             packages: packages
           }}
        end
    end
  end

  @doc """
  Get detailed information about a package from hex.pm.
  """
  @spec get_package_info(t(), String.t()) :: {:ok, map()} | {:error, Error.t()}
  def get_package_info(%__MODULE__{} = client, name) do
    with {:ok, name} <- validate_package_name(name),
         {:ok, package} <- get_package_response(client, name),
         {:ok, info} <- decode_package_info(client, package) do
      {:ok, info}
    end
  end

  @doc """
  List published versions of a package.
  """
  @spec get_package_versions(t(), String.t(), pos_integer()) :: {:ok, map()} | {:error, Error.t()}
  def get_package_versions(%__MODULE__{} = client, name, limit \\ 20) do
    if not valid_limit?(limit, 100) do
      {:error, Error.invalid_input("limit must be between 1 and 100")}
    else
      with {:ok, name} <- validate_package_name(name),
           {:ok, package} <- get_package_response(client, name) do
        releases = Map.get(package, "releases", [])
        retirements = package_retirements(package)

        with {:ok, decoded} <- decode_versions(Enum.take(releases, limit), retirements) do
          {:ok,
           %{
             name: name,
             total_versions: length(releases),
             returned: length(decoded),
             versions: decoded
           }}
        end
      end
    end
  end

  @doc """
  Get dependencies for a package version, defaulting to the latest stable version.
  """
  @spec get_package_dependencies(t(), String.t(), String.t() | nil) ::
          {:ok, map()} | {:error, Error.t()}
  def get_package_dependencies(%__MODULE__{} = client, name, version \\ nil) do
    with {:ok, name} <- validate_package_name(name),
         {:ok, package} <- get_package_response(client, name),
         {:ok, version} <- resolve_requested_version(package, name, version),
         {:ok, release} <- get_release_response(client, name, version),
         {:ok, dependencies} <- decode_requirements(release) do
      {:ok,
       %{
         name: name,
         version: version,
         total_dependencies: length(dependencies),
         dependencies: dependencies
       }}
    end
  end

  @doc """
  Get documentation links and availability from hexdocs.pm and hex.pm metadata.
  """
  @spec get_package_documentation(t(), String.t(), String.t() | nil) ::
          {:ok, map()} | {:error, Error.t()}
  def get_package_documentation(%__MODULE__{} = client, name, version \\ nil) do
    with {:ok, name} <- validate_package_name(name),
         {:ok, package} <- get_package_response(client, name),
         {:ok, version} <- resolve_requested_version(package, name, version) do
      docs_url = build_url(client.hexdocs_base, [name, version]) <> "/"
      docs_rs_style_url = build_url(client.hexdocs_base, [name, version])

      availability =
        case get_url(client, docs_rs_style_url, html_headers(client)) do
          {:ok, status, _body} when status in 200..299 -> {:ok, true}
          {:ok, 404, _body} -> {:ok, false}
          {:ok, status, body} -> {:error, api_error("hexdocs.pm", status, body)}
          {:error, error} -> {:error, error}
        end

      with {:ok, docs_available} <- availability do
        meta = package_meta(package)
        links = meta_links(meta)

        {:ok,
         %{
           name: name,
           version: version,
           docs_available: docs_available,
           docs_url: docs_url,
           docs_latest_url: build_url(client.hexdocs_base, [name]) <> "/",
           readme_url: build_url(client.hexdocs_base, [name, version, "readme.html"]),
           hex_url: build_url(client.hex_api_base, ["packages", name, version]),
           hex_latest_url: build_url(client.hex_api_base, ["packages", name]),
           docs_html_url: Map.get(package, "docs_html_url"),
           custom_documentation: link_by_name(links, ["Documentation", "Docs"]),
           homepage: link_by_name(links, ["Homepage", "Website"]),
           repository: repository_link(links),
           links: links
         }}
      end
    end
  end

  @doc """
  Get the readme for a package version as plain text from hexdocs.pm.
  """
  @spec get_package_readme(t(), String.t(), String.t() | nil, pos_integer()) ::
          {:ok, map()} | {:error, Error.t()}
  def get_package_readme(%__MODULE__{} = client, name, version \\ nil, max_chars \\ 20_000) do
    cond do
      not valid_limit?(max_chars, @max_content_chars) ->
        {:error, Error.invalid_input("max_chars must be between 1 and 200000")}

      true ->
        with {:ok, name} <- validate_package_name(name),
             {:ok, package} <- get_package_response(client, name),
             {:ok, version} <- resolve_requested_version(package, name, version) do
          url = build_url(client.hexdocs_base, [name, version, "readme.html"])
          not_found = fn -> Error.readme_not_found(name, version) end

          with {:ok, html} <- get_text(client, url, "hexdocs.pm", not_found) do
            text = html |> Html.extract_main_html() |> Html.extract_exdoc_content() |> Html.html_to_text()
            {content, truncated} = Html.truncate_chars(text, max_chars)

            {:ok,
             %{
               name: name,
               version: version,
               content: content,
               truncated: truncated
             }}
          end
        end
    end
  end

  @doc """
  Fetch a documentation page for a package version live from hexdocs.pm.
  """
  @spec get_package_docs(t(), String.t(), String.t() | nil, String.t() | nil, pos_integer()) ::
          {:ok, map()} | {:error, Error.t()}
  def get_package_docs(
        %__MODULE__{} = client,
        name,
        version \\ nil,
        page \\ nil,
        max_chars \\ 20_000
      ) do
    with :ok <- validate_content_limit(max_chars),
         {:ok, name} <- validate_package_name(name),
         {:ok, page} <- validate_docs_page(page),
         {:ok, package} <- get_package_response(client, name),
         {:ok, version} <- resolve_requested_version(package, name, version) do
      segments = [name, version | String.split(page, "/")]
      url = build_url(client.hexdocs_base, segments)
      not_found = fn -> Error.docs_not_found(name, version, page) end

      with {:ok, html} <- get_text(client, url, "hexdocs.pm", not_found) do
        text = html |> Html.extract_main_html() |> Html.extract_exdoc_content() |> Html.html_to_text()
        {content, truncated} = Html.truncate_chars(text, max_chars)

        {:ok,
         %{
           name: name,
           version: version,
           page: page,
           url: url,
           content: content,
           truncated: truncated
         }}
      end
    end
  end

  # -- Internal HTTP and decoding helpers -----------------------------------

  defp get_package_response(client, name) do
    url = build_url(client.hex_api_base, ["api", "packages", name])
    not_found = fn -> Error.package_not_found(name) end

    with {:ok, body} <- get_json(client, url, "hex.pm", not_found) do
      if is_map(body) and is_binary(Map.get(body, "name")) do
        {:ok, Map.put_new(body, "releases", [])}
      else
        {:error, Error.decode("hex.pm", "missing field `name`")}
      end
    end
  end

  defp get_release_response(client, name, version) do
    url = build_url(client.hex_api_base, ["api", "packages", name, "releases", version])
    not_found = fn -> Error.version_not_found(name, version) end

    with {:ok, body} <- get_json(client, url, "hex.pm", not_found) do
      if is_map(body) do
        {:ok, body}
      else
        {:error, Error.decode("hex.pm", "expected a JSON object")}
      end
    end
  end

  defp package_meta(package) do
    case Map.get(package, "meta") do
      meta when is_map(meta) -> meta
      _ -> %{}
    end
  end

  defp meta_links(meta) do
    case Map.get(meta, "links") do
      links when is_map(links) -> links
      _ -> %{}
    end
  end

  defp link_by_name(links, names) do
    Enum.find_value(names, fn wanted ->
      Enum.find_value(links, fn {key, value} ->
        if is_binary(key) and String.downcase(key) == String.downcase(wanted) and is_binary(value),
          do: value
      end)
    end)
  end

  defp repository_link(links) do
    link_by_name(links, ["GitHub", "Repository", "Source", "GitLab", "Bitbucket", "Code"])
  end

  defp package_retirements(package) do
    case Map.get(package, "retirements") do
      map when is_map(map) -> Map.keys(map)
      list when is_list(list) -> Enum.map(list, &retirement_version/1)
      _ -> []
    end
  end

  defp retirement_version(%{"version" => version}) when is_binary(version), do: version
  defp retirement_version(version) when is_binary(version), do: version
  defp retirement_version(_), do: nil

  defp latest_stable_version(package) do
    case Map.get(package, "latest_stable_version") do
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> latest_version_from_releases(package)
    end
  end

  defp latest_version_from_releases(package) do
    releases = Map.get(package, "releases", [])

    versions =
      releases
      |> Enum.map(fn
        %{"version" => version} when is_binary(version) -> version
        _ -> nil
      end)
      |> Enum.reject(&is_nil/1)

    stable =
      versions
      |> Enum.filter(fn version ->
        case Version.parse(version) do
          {:ok, %Version{pre: []}} -> true
          _ -> false
        end
      end)
      |> Enum.sort(fn a, b -> Version.compare(a, b) != :lt end)
      |> List.first()

    cond do
      is_binary(stable) ->
        {:ok, stable}

      true ->
        latest = Map.get(package, "latest_version")

        cond do
          is_binary(latest) and latest != "" -> {:ok, latest}
          versions != [] -> {:ok, hd(versions)}
          true -> {:error, Error.decode("hex.pm", "missing field `latest_version`")}
        end
    end
  end

  defp resolve_requested_version(package, _name, nil), do: latest_stable_version(package)

  defp resolve_requested_version(package, name, version) do
    with {:ok, version} <- validate_version(version) do
      releases = Map.get(package, "releases", [])

      exists? =
        releases == [] or
          Enum.any?(releases, fn item ->
            is_map(item) and Map.get(item, "version") == version
          end)

      if exists? do
        {:ok, version}
      else
        {:error, Error.version_not_found(name, version)}
      end
    end
  end

  defp decode_search(body) when is_list(body) do
    body
    |> Enum.reduce_while({:ok, []}, fn item, {:ok, acc} ->
      case decode_package_summary(item) do
        {:ok, summary} -> {:cont, {:ok, [summary | acc]}}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      error -> error
    end
  end

  defp decode_search(_body), do: {:error, Error.decode("hex.pm", "expected a JSON array")}

  defp decode_package_summary(item) when is_map(item) do
    with {:ok, name} <- required_string(item, "name") do
      meta = package_meta(item)
      latest_version = Map.get(item, "latest_version")
      latest_stable = Map.get(item, "latest_stable_version")

      {:ok,
       %{
         name: name,
         latest_version: if(is_binary(latest_version), do: latest_version, else: nil),
         latest_stable_version: if(is_binary(latest_stable), do: latest_stable, else: nil),
         description: optional_string(meta, "description"),
         downloads: package_downloads(item)
       }}
    end
  end

  defp decode_package_summary(_),
    do: {:error, Error.decode("hex.pm", "package entry is not an object")}

  defp package_downloads(package) do
    case Map.get(package, "downloads") do
      %{"all" => all} when is_integer(all) ->
        all

      %{"all" => all} when is_float(all) ->
        trunc(all)

      value when is_integer(value) ->
        value

      _ ->
        package
        |> Map.get("releases", [])
        |> Enum.reduce(0, fn
          %{"downloads" => %{"all" => all}}, acc when is_integer(all) -> acc + all
          _, acc -> acc
        end)
    end
  end

  defp decode_package_info(client, package) do
    with {:ok, name} <- required_string(package, "name"),
         {:ok, version} <- latest_stable_version(package),
         {:ok, docs_url} <- safe_build_url(client.hexdocs_base, [name, version]) do
      meta = package_meta(package)
      links = meta_links(meta)
      releases = Map.get(package, "releases", [])
      latest_version = Map.get(package, "latest_version")

      {:ok,
       %{
         name: name,
         version: version,
         latest_version: if(is_binary(latest_version), do: latest_version, else: version),
         latest_stable_version: Map.get(package, "latest_stable_version"),
         description: optional_string(meta, "description"),
         licenses: string_list_or_empty(meta, "licenses"),
         links: links,
         documentation: link_by_name(links, ["Documentation", "Docs"]),
         docs_url: docs_url <> "/",
         docs_html_url: Map.get(package, "docs_html_url"),
         hex_url: Map.get(package, "html_url") || build_url(client.hex_api_base, ["packages", name]),
         homepage: link_by_name(links, ["Homepage", "Website"]),
         repository: repository_link(links),
         downloads: package_downloads(package),
         recent_downloads: download_field(package, "recent"),
         releases_count: length(releases),
         inserted_at: Map.get(package, "inserted_at"),
         updated_at: Map.get(package, "updated_at")
       }}
    end
  end

  defp download_field(package, key) do
    case Map.get(package, "downloads") do
      %{^key => value} when is_integer(value) and value >= 0 -> value
      _ -> nil
    end
  end

  defp decode_versions(releases, retirements) do
    releases
    |> Enum.reduce_while({:ok, []}, fn item, {:ok, acc} ->
      case decode_version(item, retirements) do
        {:ok, version} -> {:cont, {:ok, [version | acc]}}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      error -> error
    end
  end

  defp decode_version(item, retirements) when is_map(item) do
    with {:ok, version} <- required_string(item, "version") do
      {:ok,
       %{
         version: version,
         inserted_at: Map.get(item, "inserted_at"),
         downloads: release_downloads(item),
         has_docs: Map.get(item, "has_docs") == true,
         retired: version in retirements
       }}
    end
  end

  defp decode_version(_, _),
    do: {:error, Error.decode("hex.pm", "version entry is not an object")}

  defp release_downloads(item) do
    case Map.get(item, "downloads") do
      %{"all" => all} when is_integer(all) -> all
      value when is_integer(value) -> value
      _ -> nil
    end
  end

  defp decode_requirements(release) do
    requirements = Map.get(release, "requirements", %{})

    if is_map(requirements) do
      dependencies =
        requirements
        |> Enum.map(fn {name, value} ->
          %{
            name: to_string(name),
            requirement:
              case value do
                %{"requirement" => req} when is_binary(req) -> req
                _ -> nil
              end,
            optional:
              case value do
                %{"optional" => optional} when is_boolean(optional) -> optional
                _ -> false
              end,
            app:
              case value do
                %{"app" => app} when is_binary(app) -> app
                _ -> nil
              end
          }
        end)
        |> Enum.sort_by(& &1.name)

      {:ok, dependencies}
    else
      {:error, Error.decode("hex.pm", "field `requirements` is not an object")}
    end
  end

  defp required_string(map, key) do
    case Map.fetch(map, key) do
      {:ok, value} when is_binary(value) -> {:ok, value}
      {:ok, _} -> {:error, Error.decode("hex.pm", "field `#{key}` is not a string")}
      :error -> {:error, Error.decode("hex.pm", "missing field `#{key}`")}
    end
  end

  defp optional_string(map, key) do
    case Map.get(map, key) do
      value when is_binary(value) -> value
      _ -> nil
    end
  end

  defp string_list_or_empty(map, key) do
    case Map.get(map, key) do
      list when is_list(list) -> Enum.filter(list, &is_binary/1)
      _ -> []
    end
  end

  # -- Validation -----------------------------------------------------------

  @doc false
  def validate_package_name(name) when is_binary(name) do
    trimmed = String.trim(name)

    cond do
      trimmed == "" ->
        {:error, Error.invalid_input("package name cannot be empty")}

      String.length(trimmed) > @max_package_name_len ->
        {:error,
         Error.invalid_input("package name cannot exceed #{@max_package_name_len} characters")}

      not Regex.match?(~r/^[A-Za-z0-9_-]+$/, trimmed) ->
        {:error,
         Error.invalid_input(
           "invalid package name '#{trimmed}': only ASCII letters, digits, '-' and '_' are allowed"
         )}

      true ->
        {:ok, trimmed}
    end
  end

  def validate_package_name(_),
    do: {:error, Error.invalid_input("package name must be a string")}

  @doc false
  def validate_version(version) when is_binary(version) do
    trimmed = String.trim(version)

    cond do
      trimmed == "" ->
        {:error, Error.invalid_input("version cannot be empty")}

      String.length(trimmed) > @max_version_len ->
        {:error, Error.invalid_input("version cannot exceed #{@max_version_len} characters")}

      not Regex.match?(~r/^[A-Za-z0-9._+_-]+$/, trimmed) ->
        {:error, Error.invalid_input("invalid version '#{trimmed}'")}

      true ->
        {:ok, trimmed}
    end
  end

  def validate_version(_), do: {:error, Error.invalid_input("version must be a string")}

  @doc false
  def validate_docs_page(nil), do: validate_docs_page("readme.html")

  def validate_docs_page(page) when is_binary(page) do
    page = String.trim(page)

    cond do
      page == "" ->
        {:error, Error.invalid_input("documentation page cannot be empty")}

      String.length(page) > @max_docs_page_len ->
        {:error,
         Error.invalid_input("documentation page cannot exceed #{@max_docs_page_len} characters")}

      not Regex.match?(~r/^[A-Za-z0-9._\/-]+$/, page) ->
        {:error, Error.invalid_input("invalid documentation page '#{page}'")}

      not Enum.all?(String.split(page, "/"), &(&1 != "" and &1 != "." and &1 != "..")) ->
        {:error, Error.invalid_input("invalid documentation page '#{page}'")}

      true ->
        {:ok, page}
    end
  end

  def validate_docs_page(_),
    do: {:error, Error.invalid_input("documentation page must be a string")}

  defp validate_content_limit(max_chars)
       when is_integer(max_chars) and max_chars >= 1 and max_chars <= @max_content_chars,
       do: :ok

  defp validate_content_limit(_),
    do: {:error, Error.invalid_input("max_chars must be between 1 and 200000")}

  defp valid_limit?(limit, max), do: is_integer(limit) and limit >= 1 and limit <= max

  # -- Low-level helpers ----------------------------------------------------

  defp validate_base_url(url, service) do
    uri = URI.parse(to_string(url))

    if uri.scheme in ["http", "https"] and is_binary(uri.host) and uri.host != "" do
      {:ok,
       URI.to_string(%{
         uri
         | path: String.trim_trailing(uri.path || "", "/"),
           query: nil,
           fragment: nil
       })}
    else
      {:error, Error.invalid_input("invalid #{service} base URL '#{url}'")}
    end
  end

  defp build_url(base, segments, query \\ nil) do
    encoded =
      Enum.map_join(segments, "/", fn segment ->
        URI.encode(segment, fn char -> URI.char_unreserved?(char) end)
      end)

    url = String.trim_trailing(base, "/") <> "/" <> encoded

    case query do
      nil -> url
      query when map_size(query) == 0 -> url
      query -> url <> "?" <> URI.encode_query(query)
    end
  end

  defp safe_build_url(base, segments), do: {:ok, build_url(base, segments)}

  defp json_headers(client) do
    [{"user-agent", client.user_agent}, {"accept", "application/json"}]
  end

  defp html_headers(client) do
    [
      {"user-agent", client.user_agent},
      {"accept", "text/html, application/xhtml+xml, */*"}
    ]
  end

  defp get_url(client, url, headers, redirects_left \\ @max_redirects) do
    request = Finch.build(:get, url, headers)

    result =
      try do
        Finch.request(request, client.finch, receive_timeout: client.receive_timeout)
      rescue
        error -> {:error, {:request_failed, error}}
      catch
        :exit, reason -> {:error, {:request_failed, reason}}
      end

    case result do
      {:ok, %Finch.Response{status: status, headers: response_headers, body: body}}
      when status in [301, 302, 303, 307, 308] and redirects_left > 0 ->
        case location(response_headers) do
          nil ->
            {:ok, status, body}

          location ->
            case URI.merge(url, location) do
              %URI{} = merged ->
                get_url(client, URI.to_string(merged), headers, redirects_left - 1)

              _ ->
                {:error, Error.http("invalid redirect location")}
            end
        end

      {:ok, %Finch.Response{status: status, body: body}} ->
        {:ok, status, body}

      {:error, reason} ->
        {:error, Error.http(reason)}
    end
  end

  defp location(headers) do
    Enum.find_value(headers, fn
      {"location", value} -> value
      {"Location", value} -> value
      _ -> nil
    end)
  end

  defp get_json(client, url, service, not_found) do
    case get_url(client, url, json_headers(client)) do
      {:ok, 404, _body} ->
        {:error, not_found.()}

      {:ok, status, body} when status in 200..299 ->
        case Jason.decode(body) do
          {:ok, decoded} -> {:ok, decoded}
          {:error, reason} -> {:error, Error.decode(service, reason)}
        end

      {:ok, status, body} ->
        {:error, api_error(service, status, body)}

      {:error, error} ->
        {:error, error}
    end
  end

  defp get_text(client, url, service, not_found) do
    case get_url(client, url, html_headers(client)) do
      {:ok, 404, _body} -> {:error, not_found.()}
      {:ok, status, body} when status in 200..299 -> {:ok, body}
      {:ok, status, body} -> {:error, api_error(service, status, body)}
      {:error, error} -> {:error, error}
    end
  end

  defp api_error(service, status, body) do
    message =
      case Jason.decode(body || "") do
        {:ok, %{"message" => message}} when is_binary(message) ->
          message

        {:ok, %{"errors" => [%{"detail" => detail} | _]}} when is_binary(detail) ->
          detail

        _ ->
          text = String.trim(body || "")

          if text == "" do
            "HTTP #{status}"
          else
            text |> String.codepoints() |> Enum.take(300) |> Enum.join()
          end
      end

    Error.api(service, status, message)
  end
end
