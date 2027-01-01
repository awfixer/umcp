defmodule Ex.Error do
  @moduledoc """
  Errors raised while querying hex.pm, hexdocs.pm, or validating input.
  """

  defexception [:kind, :message, :details]

  @type t :: %__MODULE__{
          kind: atom(),
          message: String.t(),
          details: map() | nil
        }

  @spec invalid_input(String.t()) :: t()
  def invalid_input(message) do
    %__MODULE__{kind: :invalid_input, message: "invalid input: " <> message}
  end

  @spec http(term()) :: t()
  def http(reason) do
    %__MODULE__{kind: :http, message: "HTTP request failed: " <> format_reason(reason)}
  end

  @spec package_not_found(String.t()) :: t()
  def package_not_found(name) do
    %__MODULE__{
      kind: :package_not_found,
      message: "package '#{name}' was not found on hex.pm",
      details: %{name: name}
    }
  end

  @spec version_not_found(String.t(), String.t()) :: t()
  def version_not_found(name, version) do
    %__MODULE__{
      kind: :version_not_found,
      message: "version '#{version}' of package '#{name}' was not found on hex.pm",
      details: %{name: name, version: version}
    }
  end

  @spec readme_not_found(String.t(), String.t()) :: t()
  def readme_not_found(name, version) do
    %__MODULE__{
      kind: :readme_not_found,
      message: "readme for package '#{name}' version '#{version}' was not found on hexdocs.pm",
      details: %{name: name, version: version}
    }
  end

  @spec docs_not_found(String.t(), String.t(), String.t()) :: t()
  def docs_not_found(name, version, page) do
    %__MODULE__{
      kind: :docs_not_found,
      message:
        "documentation page '#{page}' for package '#{name}' version '#{version}' was not found on hexdocs.pm",
      details: %{name: name, version: version, page: page}
    }
  end

  @spec api(String.t(), non_neg_integer(), String.t()) :: t()
  def api(service, status, message) do
    %__MODULE__{
      kind: :api,
      message: "#{service} returned HTTP #{status}: #{message}",
      details: %{service: service, status: status, upstream_message: message}
    }
  end

  @spec decode(String.t(), term()) :: t()
  def decode(service, reason) do
    %__MODULE__{
      kind: :decode,
      message: "failed to decode #{service} response: #{format_reason(reason)}",
      details: %{service: service}
    }
  end

  defp format_reason(reason) when is_binary(reason), do: reason
  defp format_reason(%{__exception__: true} = error), do: Exception.message(error)
  defp format_reason(reason), do: inspect(reason)
end
