defmodule Rs.RegistryClient do
  @moduledoc """
  HTTP client for the crates.io and docs.rs APIs.

  All upstream data is fetched live per call. Responses are returned as maps
  with atom keys that serialize directly to the documented JSON shapes.
  """

  alias Rs.{Error, Html}

  @default_crates_io_url "https://crates.io"
  @default_docs_rs_url "https://docs.rs"
  @user_agent "rs/0.1.0"
  @max_crate_name_len 64
  @max_version_len 128
  @max_query_len 512
  @max_docs_page_len 512
  @max_content_chars 200_000
  @default_receive_timeout 30_000
  @max_redirects 10

  defstruct [
    :crates_io_base,
    :docs_rs_base,
    finch: Rs.Finch,
    user_agent: @user_agent,
    receive_timeout: @default_receive_timeout
  ]

  @type t :: %__MODULE__{
          crates_io_base: String.t(),
          docs_rs_base: String.t(),
          finch: atom(),
          user_agent: String.t(),
          receive_timeout: pos_integer()
        }

  @doc """
  Create a client using the public crates.io and docs.rs endpoints.
  """
  @spec new(keyword()) :: {:ok, t()} | {:error, Error.t()}
  def new(opts \\ []) do
    crates = Keyword.get(opts, :crates_io_base, @default_crates_io_url)
    docs = Keyword.get(opts, :docs_rs_base, @default_docs_rs_url)
    with_base_urls(crates, docs, opts)
  end

  @doc """
  Create a client with custom service base URLs (useful for tests and proxies).
  """
  @spec with_base_urls(String.t(), String.t(), keyword()) ::
          {:ok, t()} | {:error, Error.t()}
  def with_base_urls(crates_io_base, docs_rs_base, opts \\ []) do
    with {:ok, crates} <- validate_base_url(crates_io_base, "crates.io"),
         {:ok, docs} <- validate_base_url(docs_rs_base, "docs.rs") do
      {:ok,
       %__MODULE__{
         crates_io_base: crates,
         docs_rs_base: docs,
         finch: Keyword.get(opts, :finch, Rs.Finch),
         user_agent: Keyword.get(opts, :user_agent, @user_agent),
         receive_timeout: Keyword.get(opts, :receive_timeout, @default_receive_timeout)
       }}
    end
  end

  @doc """
  Create a client with custom base URLs, raising on invalid configuration.
  """
  @spec with_base_urls!(String.t(), String.t(), keyword()) :: t()
  def with_base_urls!(crates_io_base, docs_rs_base, opts \\ []) do
    case with_base_urls(crates_io_base, docs_rs_base, opts) do
      {:ok, client} -> client
      {:error, error} -> raise error
    end
  end

  @doc """
  Search for crates on crates.io.
  """
  @spec search_crates(t(), String.t(), pos_integer()) ::
          {:ok, map()} | {:error, Error.t()}
  def search_crates(%__MODULE__{} = client, query, limit \\ 10) do
    query = String.trim(to_string(query))

    cond do
      query == "" ->
        {:error, Error.invalid_input("search query cannot be empty")}

      String.length(query) > @max_query_len ->
        {:error,
         Error.invalid_input("search query cannot exceed #{@max_query_len} characters")}

      not valid_limit?(limit, 100) ->
        {:error, Error.invalid_input("limit must be between 1 and 100")}

      true ->
        url =
          build_url(client.crates_io_base, ["api", "v1", "crates"], %{
            "q" => query,
            "per_page" => Integer.to_string(limit),
            "sort" => "relevance"
          })

        not_found = fn ->
          Error.api("crates.io", 404, "search endpoint not found")
        end

        with {:ok, body} <- get_json(client, url, "crates.io", not_found),
             {:ok, crates} <- decode_search(body) do
          {:ok,
           %{
             query: query,
             limit: limit,
             returned: length(crates),
             crates: crates
           }}
        end
    end
  end

  @doc """
  Get detailed information about a crate from crates.io.
  """
  @spec get_crate_info(t(), String.t()) :: {:ok, map()} | {:error, Error.t()}
  def get_crate_info(%__MODULE__{} = client, name) do
    with {:ok, response} <- get_crate_response(client, name),
         {:ok, info} <- decode_crate_info(response, client) do
      {:ok, info}
    end
  end

  @doc """
  List published versions of a crate.
  """
  @spec get_crate_versions(t(), String.t(), pos_integer()) ::
          {:ok, map()} | {:error, Error.t()}
  def get_crate_versions(%__MODULE__{} = client, name, limit \\ 20) do
    if not valid_limit?(limit, 100) do
      {:error, Error.invalid_input("limit must be between 1 and 100")}
    else
      with {:ok, response} <- get_crate_response(client, name),
           {:ok, validated_name} <- validate_crate_name(name) do
        versions = Map.get(response, "versions", [])
        total_versions = length(versions)

        with {:ok, decoded} <- decode_versions(Enum.take(versions, limit)) do
          {:ok,
           %{
             name: validated_name,
             total_versions: total_versions,
             returned: length(decoded),
             versions: decoded
           }}
        end
      end
    end
  end

  @doc """
  Get dependencies for a crate version, defaulting to the latest version.
  """
  @spec get_crate_dependencies(t(), String.t(), String.t() | nil) ::
          {:ok, map()} | {:error, Error.t()}
  def get_crate_dependencies(%__MODULE__{} = client, name, version \\ nil) do
    with {:ok, name} <- validate_crate_name(name),
         {:ok, response} <- get_crate_response(client, name),
         {:ok, version} <- resolve_requested_version(response, name, version) do
      url =
        build_url(client.crates_io_base, [
          "api",
          "v1",
          "crates",
          name,
          version,
          "dependencies"
        ])

      not_found = fn -> Error.version_not_found(name, version) end

      with {:ok, body} <- get_json(client, url, "crates.io", not_found),
           {:ok, dependencies} <- decode_dependencies(body) do
        {:ok,
         %{
           name: name,
           version: version,
           total_dependencies: length(dependencies),
           dependencies: dependencies
         }}
      end
    end
  end

  @doc """
  Get documentation links from docs.rs and metadata from crates.io.
  """
  @spec get_crate_documentation(t(), String.t(), String.t() | nil) ::
          {:ok, map()} | {:error, Error.t()}
  def get_crate_documentation(%__MODULE__{} = client, name, version \\ nil) do
    with {:ok, name} <- validate_crate_name(name),
         {:ok, response} <- get_crate_response(client, name),
         {:ok, version} <- resolve_requested_version(response, name, version),
         crate_data when is_map(crate_data) <- Map.get(response, "crate") do
      crate_page_url = build_url(client.docs_rs_base, ["crate", name, version])
      docs_rs_url = build_url(client.docs_rs_base, [name, version])

      availability =
        case get_url(client, docs_rs_url, html_headers(client)) do
          {:ok, status, _body} when status in 200..299 ->
            {:ok, true}

          {:ok, 404, _body} ->
            {:ok, false}

          {:ok, status, body} ->
            {:error, api_error("docs.rs", status, body)}

          {:error, error} ->
            {:error, error}
        end

      with {:ok, docs_rs_available} <- availability do
        {:ok,
         %{
           name: name,
           version: version,
           docs_rs_available: docs_rs_available,
           docs_rs_url: docs_rs_url,
           docs_rs_crate_page_url: crate_page_url,
           docs_rs_latest_url: build_url(client.docs_rs_base, [name]),
           readme_url:
             build_url(client.crates_io_base, [
               "api",
               "v1",
               "crates",
               name,
               version,
               "readme"
             ]),
           custom_documentation: Map.get(crate_data, "documentation"),
           homepage: Map.get(crate_data, "homepage"),
           repository: Map.get(crate_data, "repository")
         }}
      end
    else
      nil -> {:error, Error.decode("crates.io", "missing field `crate`")}
      other -> other
    end
  end

  @doc """
  Get the readme for a crate version as plain text.
  """
  @spec get_crate_readme(t(), String.t(), String.t() | nil, pos_integer()) ::
          {:ok, map()} | {:error, Error.t()}
  def get_crate_readme(%__MODULE__{} = client, name, version \\ nil, max_chars \\ 20_000) do
    cond do
      not valid_limit?(max_chars, @max_content_chars) ->
        {:error, Error.invalid_input("max_chars must be between 1 and 200000")}

      true ->
        with {:ok, name} <- validate_crate_name(name),
             {:ok, response} <- get_crate_response(client, name),
             {:ok, version} <- resolve_requested_version(response, name, version) do
          url =
            build_url(client.crates_io_base, [
              "api",
              "v1",
              "crates",
              name,
              version,
              "readme"
            ])

          not_found = fn -> Error.readme_not_found(name, version) end

          with {:ok, html} <- get_text(client, url, "crates.io", not_found) do
            text = Html.html_to_text(html)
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
  Fetch a documentation page for a crate version live from docs.rs.
  """
  @spec get_crate_docs(t(), String.t(), String.t() | nil, String.t() | nil, pos_integer()) ::
          {:ok, map()} | {:error, Error.t()}
  def get_crate_docs(
        %__MODULE__{} = client,
        name,
        version \\ nil,
        page \\ nil,
        max_chars \\ 20_000
      ) do
    with :ok <- validate_content_limit(max_chars),
         {:ok, name} <- validate_crate_name(name),
         {:ok, page} <- validate_docs_page(page),
         {:ok, response} <- get_crate_response(client, name),
         {:ok, version} <- resolve_requested_version(response, name, version) do
      ident = String.replace(name, "-", "_")

      segments = [name, version, ident | String.split(page, "/")]
      url = build_url(client.docs_rs_base, segments)

      not_found = fn -> Error.docs_not_found(name, version, page) end

      with {:ok, html} <- get_text(client, url, "docs.rs", not_found) do
        text = Html.html_to_text(Html.extract_main_html(html))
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

  defp get_crate_response(client, name) do
    with {:ok, name} <- validate_crate_name(name) do
      url = build_url(client.crates_io_base, ["api", "v1", "crates", name])
      not_found = fn -> Error.crate_not_found(name) end

      with {:ok, body} <- get_json(client, url, "crates.io", not_found) do
        if is_map(body) and is_map(Map.get(body, "crate")) do
          {:ok, Map.put_new(body, "versions", [])}
        else
          {:error, Error.decode("crates.io", "missing field `crate`")}
        end
      end
    end
  end

  defp latest_version(crate_data) do
    case Map.get(crate_data, "max_stable_version") do
      version when is_binary(version) and version != "" ->
        {:ok, version}

      _ ->
        case Map.get(crate_data, "max_version") do
          version when is_binary(version) and version != "" -> {:ok, version}
          _ -> {:error, Error.decode("crates.io", "missing field `max_version`")}
        end
    end
  end

  defp resolve_requested_version(response, _name, nil) do
    case Map.get(response, "crate") do
      crate_data when is_map(crate_data) -> latest_version(crate_data)
      _ -> {:error, Error.decode("crates.io", "missing field `crate`")}
    end
  end

  defp resolve_requested_version(response, name, version) do
    with {:ok, version} <- validate_version(version) do
      versions = Map.get(response, "versions", [])

      exists? =
        versions == [] or
          Enum.any?(versions, fn item ->
            is_map(item) and Map.get(item, "num") == version
          end)

      if exists? do
        {:ok, version}
      else
        {:error, Error.version_not_found(name, version)}
      end
    end
  end

  defp decode_search(body) when is_map(body) do
    crates = Map.get(body, "crates", [])

    if is_list(crates) do
      decoded =
        Enum.reduce_while(crates, {:ok, []}, fn item, {:ok, acc} ->
          case decode_crate_summary(item) do
            {:ok, summary} -> {:cont, {:ok, [summary | acc]}}
            {:error, error} -> {:halt, {:error, error}}
          end
        end)

      with {:ok, list} <- decoded, do: {:ok, Enum.reverse(list)}
    else
      {:error, Error.decode("crates.io", "field `crates` is not a list")}
    end
  end

  defp decode_search(_body), do: {:error, Error.decode("crates.io", "expected a JSON object")}

  defp decode_crate_summary(item) when is_map(item) do
    with {:ok, name} <- required_string(item, "name"),
         {:ok, max_version} <- required_string(item, "max_version"),
         {:ok, downloads} <- required_integer(item, "downloads") do
      {:ok,
       %{
         name: name,
         max_version: max_version,
         description: optional_string(item, "description"),
         downloads: downloads
       }}
    end
  end

  defp decode_crate_summary(_),
    do: {:error, Error.decode("crates.io", "crate entry is not an object")}

  defp decode_crate_info(response, client) do
    case Map.get(response, "crate") do
      crate_data when is_map(crate_data) ->
        decode_crate_info_map(response, crate_data, client)

      _ ->
        {:error, Error.decode("crates.io", "missing field `crate`")}
    end
  end

  defp decode_crate_info_map(response, crate_data, client) do
    with {:ok, name} <- required_string(crate_data, "name"),
         {:ok, max_version} <- required_string(crate_data, "max_version"),
         {:ok, version} <- latest_version(crate_data),
         {:ok, downloads} <- required_integer(crate_data, "downloads"),
         {:ok, created_at} <- required_string(crate_data, "created_at"),
         {:ok, updated_at} <- required_string(crate_data, "updated_at"),
         {:ok, keywords} <- string_list(crate_data, "keywords"),
         {:ok, categories} <- string_list(crate_data, "categories"),
         {:ok, docs_rs_url} <- safe_build_url(client.docs_rs_base, [name, version]) do
      versions = Map.get(response, "versions", [])

      license =
        versions
        |> Enum.find(fn item -> is_map(item) and Map.get(item, "num") == version end)
        |> case do
          %{"license" => license} -> license
          _ -> nil
        end

      {:ok,
       %{
         name: name,
         version: version,
         max_version: max_version,
         max_stable_version: optional_string(crate_data, "max_stable_version"),
         description: optional_string(crate_data, "description"),
         documentation: optional_string(crate_data, "documentation"),
         docs_rs_url: docs_rs_url,
         homepage: optional_string(crate_data, "homepage"),
         repository: optional_string(crate_data, "repository"),
         license: license,
         keywords: keywords,
         categories: categories,
         downloads: downloads,
         recent_downloads: optional_integer(crate_data, "recent_downloads"),
         created_at: created_at,
         updated_at: updated_at
       }}
    else
      {:error, error} -> {:error, error}
    end
  end

  defp decode_versions(versions) do
    versions
    |> Enum.reduce_while({:ok, []}, fn item, {:ok, acc} ->
      case decode_version(item) do
        {:ok, version} -> {:cont, {:ok, [version | acc]}}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      error -> error
    end
  end

  defp decode_version(item) when is_map(item) do
    with {:ok, num} <- required_string(item, "num"),
         {:ok, created_at} <- required_string(item, "created_at"),
         {:ok, downloads} <- required_integer(item, "downloads"),
         {:ok, yanked} <- required_boolean(item, "yanked"),
         {:ok, features} <- features_map(item) do
      {:ok,
       %{
         num: num,
         created_at: created_at,
         downloads: downloads,
         yanked: yanked,
         license: optional_string(item, "license"),
         features: features
       }}
    end
  end

  defp decode_version(_),
    do: {:error, Error.decode("crates.io", "version entry is not an object")}

  defp features_map(item) do
    case Map.get(item, "features", %{}) do
      features when is_map(features) ->
        if Enum.all?(features, fn {key, value} ->
             is_binary(key) and is_list(value) and Enum.all?(value, &is_binary/1)
           end) do
          {:ok, features}
        else
          {:error, Error.decode("crates.io", "invalid `features` field")}
        end

      _ ->
        {:error, Error.decode("crates.io", "invalid `features` field")}
    end
  end

  defp decode_dependencies(body) when is_map(body) do
    dependencies = Map.get(body, "dependencies", [])

    if is_list(dependencies) do
      dependencies
      |> Enum.reduce_while({:ok, []}, fn item, {:ok, acc} ->
        case decode_dependency(item) do
          {:ok, dependency} -> {:cont, {:ok, [dependency | acc]}}
          {:error, error} -> {:halt, {:error, error}}
        end
      end)
      |> case do
        {:ok, list} -> {:ok, Enum.reverse(list)}
        error -> error
      end
    else
      {:error, Error.decode("crates.io", "field `dependencies` is not a list")}
    end
  end

  defp decode_dependencies(_),
    do: {:error, Error.decode("crates.io", "expected a JSON object")}

  defp decode_dependency(item) when is_map(item) do
    with {:ok, crate_id} <- required_string(item, "crate_id"),
         {:ok, req} <- required_string(item, "req"),
         {:ok, optional} <- required_boolean(item, "optional"),
         {:ok, default_features} <- required_boolean(item, "default_features"),
         {:ok, features} <- string_list(item, "features"),
         {:ok, kind} <- required_string(item, "kind") do
      {:ok,
       %{
         name: crate_id,
         req: req,
         kind: kind,
         optional: optional,
         default_features: default_features,
         features: features,
         target: optional_string(item, "target")
       }}
    end
  end

  defp decode_dependency(_),
    do: {:error, Error.decode("crates.io", "dependency entry is not an object")}

  defp required_string(map, key) do
    case Map.fetch(map, key) do
      {:ok, value} when is_binary(value) -> {:ok, value}
      {:ok, _} -> {:error, Error.decode("crates.io", "field `#{key}` is not a string")}
      :error -> {:error, Error.decode("crates.io", "missing field `#{key}`")}
    end
  end

  defp optional_string(map, key) do
    case Map.get(map, key) do
      value when is_binary(value) -> value
      _ -> nil
    end
  end

  defp required_integer(map, key) do
    case Map.fetch(map, key) do
      {:ok, value} when is_integer(value) and value >= 0 -> {:ok, value}
      {:ok, _} -> {:error, Error.decode("crates.io", "field `#{key}` is not an unsigned integer")}
      :error -> {:error, Error.decode("crates.io", "missing field `#{key}`")}
    end
  end

  defp optional_integer(map, key) do
    case Map.get(map, key) do
      value when is_integer(value) and value >= 0 -> value
      _ -> nil
    end
  end

  defp required_boolean(map, key) do
    case Map.fetch(map, key) do
      {:ok, value} when is_boolean(value) -> {:ok, value}
      {:ok, _} -> {:error, Error.decode("crates.io", "field `#{key}` is not a boolean")}
      :error -> {:error, Error.decode("crates.io", "missing field `#{key}`")}
    end
  end

  defp string_list(map, key) do
    case Map.get(map, key, []) do
      list when is_list(list) ->
        if Enum.all?(list, &is_binary/1) do
          {:ok, list}
        else
          {:error, Error.decode("crates.io", "field `#{key}` is not a list of strings")}
        end

      _ ->
        {:error, Error.decode("crates.io", "field `#{key}` is not a list")}
    end
  end

  # -- Validation -----------------------------------------------------------

  @doc false
  def validate_crate_name(name) when is_binary(name) do
    trimmed = String.trim(name)

    cond do
      trimmed == "" ->
        {:error, Error.invalid_input("crate name cannot be empty")}

      String.length(trimmed) > @max_crate_name_len ->
        {:error,
         Error.invalid_input("crate name cannot exceed #{@max_crate_name_len} characters")}

      not Regex.match?(~r/^[A-Za-z0-9_-]+$/, trimmed) ->
        {:error,
         Error.invalid_input(
           "invalid crate name '#{trimmed}': only ASCII letters, digits, '-' and '_' are allowed"
         )}

      true ->
        {:ok, trimmed}
    end
  end

  def validate_crate_name(_), do: {:error, Error.invalid_input("crate name must be a string")}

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
  def validate_docs_page(nil), do: validate_docs_page("index.html")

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

  defp valid_limit?(limit, max),
    do: is_integer(limit) and limit >= 1 and limit <= max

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
    encoded = Enum.map_join(segments, "/", fn segment -> URI.encode(segment, fn char -> URI.char_unreserved?(char) end) end)
    url = String.trim_trailing(base, "/") <> "/" <> encoded

    case query do
      nil -> url
      query when map_size(query) == 0 -> url
      query -> url <> "?" <> URI.encode_query(query)
    end
  end

  defp safe_build_url(base, segments) do
    {:ok, build_url(base, segments)}
  end

  defp json_headers(client) do
    [
      {"user-agent", client.user_agent},
      {"accept", "application/json"}
    ]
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
