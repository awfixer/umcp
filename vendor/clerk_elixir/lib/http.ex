defmodule Clerk.HTTP do
  @moduledoc """
  HTTP client for the Clerk Backend API.

  All requests return `{:ok, decoded_body}` for successful responses or
  `{:error, reason}` for unsuccessful HTTP statuses, invalid JSON, and network
  failures.
  """

  @domain "https://api.clerk.com"

  @type reason ::
          %{optional(String.t()) => term()}
          | {:http_error, non_neg_integer(), String.t()}
          | {:request_failed, term()}
          | {:decode_failed, String.t(), term()}

  @spec get(String.t(), map(), keyword()) :: {:ok, term()} | {:error, reason()}
  def get(url, params \\ %{}, opts \\ []) do
    :get |> Finch.build(url(url, params), headers(opts)) |> request(opts)
  end

  @spec post(String.t(), term(), map(), keyword()) :: {:ok, term()} | {:error, reason()}
  def post(url, body, query_params \\ %{}, opts \\ []) do
    :post
    |> Finch.build(url(url, query_params), headers(opts), Jason.encode!(body))
    |> request(opts)
  end

  @spec post_form(String.t(), term(), map(), keyword()) :: {:ok, term()} | {:error, reason()}
  def post_form(url, multipart, query_params \\ %{}, opts \\ []) do
    content_type = Multipart.content_type(multipart, "multipart/form-data")
    opts = Keyword.put(opts, :content_type, content_type)

    :post
    |> Finch.build(
      url(url, query_params),
      headers(opts),
      {:stream, Multipart.body_stream(multipart)}
    )
    |> request(opts)
  end

  @spec put_form(String.t(), term(), map(), keyword()) :: {:ok, term()} | {:error, reason()}
  def put_form(url, multipart, query_params \\ %{}, opts \\ []) do
    content_type = Multipart.content_type(multipart, "multipart/form-data")
    opts = Keyword.put(opts, :content_type, content_type)

    :put
    |> Finch.build(
      url(url, query_params),
      headers(opts),
      {:stream, Multipart.body_stream(multipart)}
    )
    |> request(opts)
  end

  @spec patch(String.t(), term(), map(), keyword()) :: {:ok, term()} | {:error, reason()}
  def patch(url, body, query_params \\ %{}, opts \\ []) do
    :patch
    |> Finch.build(url(url, query_params), headers(opts), Jason.encode!(body))
    |> request(opts)
  end

  @spec put(String.t(), term(), map(), keyword()) :: {:ok, term()} | {:error, reason()}
  def put(url, body, query_params \\ %{}, opts \\ []) do
    :put
    |> Finch.build(url(url, query_params), headers(opts), Jason.encode!(body))
    |> request(opts)
  end

  @spec delete(String.t(), map(), keyword()) :: {:ok, term()} | {:error, reason()}
  def delete(url, query_params \\ %{}, opts \\ []) do
    :delete |> Finch.build(url(url, query_params), headers(opts)) |> request(opts)
  end

  @doc false
  def encode_query(params) when is_map(params) do
    params
    |> Enum.flat_map(fn {k, v} ->
      if is_list(v) do
        Enum.map(v, fn x -> {k, x} end)
      else
        [{k, v}]
      end
    end)
    |> URI.encode_query()
  end

  defp url(path, params) do
    query = encode_query(params)

    case query do
      "" -> "#{@domain}#{path}"
      query -> "#{@domain}#{path}?#{query}"
    end
  end

  defp headers(opts) do
    config = config(opts)
    headers = Keyword.get(opts, :headers, [])
    content_type = Keyword.get(opts, :content_type, "application/json")
    secret_key = Keyword.get(opts, :secret_key, config.secret_key)

    auth_headers =
      if is_binary(secret_key) and secret_key != "" do
        [{"Authorization", "Bearer #{secret_key}"}]
      else
        []
      end

    [{"Content-Type", content_type} | auth_headers] ++ headers
  end

  defp request(req, opts) do
    http_name = config(opts).http_name

    request_opts =
      [receive_timeout: Keyword.get(opts, :receive_timeout, 30_000)]
      |> Keyword.merge(Keyword.take(opts, [:pool_timeout, :request_timeout]))

    try do
      req |> Finch.request(http_name, request_opts) |> handle_response()
    rescue
      error -> {:error, {:request_failed, error}}
    catch
      :exit, reason -> {:error, {:request_failed, reason}}
    end
  end

  defp config(opts) do
    case Keyword.get(opts, :config) do
      %Clerk.Config{} = config -> config
      nil -> Clerk.Config.default()
    end
  end

  defp handle_response({:ok, %Finch.Response{status: status, body: body}})
       when status in 200..299 do
    decode_success(body)
  end

  defp handle_response({:ok, %Finch.Response{status: status, body: body}}) do
    case decode_json(body) do
      {:ok, decoded} when is_map(decoded) ->
        {:error, decoded}

      _ ->
        {:error, {:http_error, status, to_string(body)}}
    end
  end

  defp handle_response({:error, reason}), do: {:error, {:request_failed, reason}}

  defp decode_success(body) when body in [nil, ""], do: {:ok, nil}

  defp decode_success(body) do
    case decode_json(body) do
      {:ok, decoded} -> {:ok, decoded}
      {:error, reason} -> {:error, {:decode_failed, body, reason}}
    end
  end

  defp decode_json(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, decoded} -> {:ok, decoded}
      {:error, reason} -> {:error, reason}
    end
  end

  defp decode_json(other), do: {:error, {:unexpected_body, other}}
end
