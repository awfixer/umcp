defmodule Rs.Origin do
  @moduledoc """
  Origin access control for the Streamable HTTP transport.

  Public deployments run behind a Cloudflare Worker. The guard restricts
  requests to Cloudflare's published IP ranges (as reported by the Fly.io
  proxy in `fly-client-ip`), or to loopback when developing locally, and
  requires the shared secret header that the Worker injects.
  """

  import Bitwise

  @origin_secret_header "x-rs-origin-secret"
  @legacy_origin_secret_header "x-mcprs-origin-secret"
  @fly_client_ip_header "fly-client-ip"

  # Cloudflare's published IP ranges (https://www.cloudflare.com/ips/).
  @cloudflare_cidrs [
    "173.245.48.0/20",
    "103.21.244.0/22",
    "103.22.200.0/22",
    "103.31.4.0/22",
    "141.101.64.0/18",
    "108.162.192.0/18",
    "190.93.240.0/20",
    "188.114.96.0/20",
    "197.234.240.0/22",
    "198.41.128.0/17",
    "162.158.0.0/15",
    "104.16.0.0/13",
    "104.24.0.0/14",
    "172.64.0.0/13",
    "131.0.72.0/22",
    "2400:cb00::/32",
    "2606:4700::/32",
    "2803:f800::/32",
    "2405:b500::/32",
    "2405:8100::/32",
    "2a06:98c0::/29",
    "2c0f:f248::/32"
  ]

  @type ip :: :inet.ip_address()

  @doc """
  The canonical header carrying the shared origin secret.
  """
  def origin_secret_header, do: @origin_secret_header

  @doc """
  Legacy header accepted for compatibility with the former mcprs deployment.
  """
  def legacy_origin_secret_header, do: @legacy_origin_secret_header

  @doc """
  The header set by the Fly.io proxy with the connecting client's IP address.
  """
  def client_ip_header, do: @fly_client_ip_header

  @doc """
  Build a guard with an explicit shared secret, or `nil` to allow only loopback.
  """
  @spec new(String.t() | nil) :: String.t() | nil
  def new(secret) when is_binary(secret) and secret != "", do: secret
  def new(_), do: nil

  @doc """
  Read the expected secret from application config or the environment.
  """
  @spec secret_from_env() :: String.t() | nil
  def secret_from_env do
    new(
      Application.get_env(:rs, :origin_secret) ||
        System.get_env("RS_ORIGIN_SECRET") ||
        System.get_env("MCPRS_ORIGIN_SECRET") ||
        nil
    )
  end

  @doc """
  Decide whether a request from `client_ip` carrying `presented_secret` may
  reach the guarded endpoint.
  """
  @spec authorize(ip() | nil, String.t() | nil, String.t() | nil) :: boolean()
  def authorize(client_ip, presented_secret, expected_secret) do
    case parse_ip(client_ip) do
      {:ok, address} ->
        ip = normalize_ip(address)

        if loopback?(ip) or is_cloudflare_ip?(ip) do
          case new(expected_secret) do
            nil ->
              loopback?(ip)

            expected ->
              is_binary(presented_secret) and constant_time_eq(presented_secret, expected)
          end
        else
          false
        end

      :error ->
        false
    end
  end

  @doc """
  Whether `ip` falls inside one of Cloudflare's published ranges.
  """
  @spec is_cloudflare_ip?(ip() | String.t() | nil) :: boolean()
  def is_cloudflare_ip?(ip) do
    case parse_ip(ip) do
      {:ok, address} ->
        normalized = normalize_ip(address)
        Enum.any?(cloudflare_ranges(), &cidr_contains?(&1, normalized))

      :error ->
        false
    end
  end

  @doc """
  Whether `ip` is a loopback address.
  """
  @spec is_loopback_ip?(ip() | String.t() | nil) :: boolean()
  def is_loopback_ip?(ip) do
    case parse_ip(ip) do
      {:ok, address} -> loopback?(normalize_ip(address))
      :error -> false
    end
  end

  @doc """
  Extract the connecting client IP from request headers and peer address.
  """
  @spec request_client_ip(String.t() | nil, ip() | nil) :: ip() | nil
  def request_client_ip(nil, peer_ip), do: peer_ip

  def request_client_ip(header_value, _peer_ip) when is_binary(header_value) do
    case parse_ip(String.trim(header_value)) do
      {:ok, ip} -> normalize_ip(ip)
      :error -> nil
    end
  end

  @doc """
  Constant-time comparison for secrets.
  """
  @spec constant_time_eq(String.t(), String.t()) :: boolean()
  def constant_time_eq(left, right) when is_binary(left) and is_binary(right) do
    if byte_size(left) != byte_size(right) do
      false
    else
      left
      |> :binary.bin_to_list()
      |> Enum.zip(:binary.bin_to_list(right))
      |> Enum.reduce(0, fn {l, r}, acc -> bor(acc, bxor(l, r)) end)
      |> Kernel.==(0)
    end
  end

  def constant_time_eq(_left, _right), do: false

  @doc """
  Parse an IP address from a string or an `:inet` tuple.
  """
  @spec parse_ip(ip() | String.t() | nil) :: {:ok, ip()} | :error
  def parse_ip(address) when is_tuple(address) do
    case tuple_size(address) do
      4 ->
        if Enum.all?(Tuple.to_list(address), &(is_integer(&1) and &1 >= 0 and &1 <= 255)) do
          {:ok, address}
        else
          :error
        end

      8 ->
        if Enum.all?(Tuple.to_list(address), &(is_integer(&1) and &1 >= 0 and &1 <= 65_535)) do
          {:ok, address}
        else
          :error
        end

      _ ->
        :error
    end
  end

  def parse_ip(address) when is_binary(address) do
    charlist = String.to_charlist(address)

    case :inet.parse_ipv4_address(charlist) do
      {:ok, ip} ->
        {:ok, ip}

      {:error, _} ->
        case :inet.parse_ipv6_address(charlist) do
          {:ok, ip} -> {:ok, ip}
          {:error, _} -> :error
        end
    end
  end

  def parse_ip(_), do: :error

  defp loopback?({127, _, _, _}), do: true
  defp loopback?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp loopback?(_), do: false

  defp normalize_ip({0, 0, 0, 0, 0, 0xFFFF, _a, _b} = ipv6) do
    # IPv4-mapped IPv6 address.
    <<_::96, a::8, b::8, c::8, d::8>> = ipv6_to_binary(ipv6)
    {a, b, c, d}
  end

  defp normalize_ip(ip), do: ip

  defp ipv6_to_binary({a, b, c, d, e, f, g, h}) do
    <<a::16, b::16, c::16, d::16, e::16, f::16, g::16, h::16>>
  end

  defp ipv4_to_binary({a, b, c, d}), do: <<a, b, c, d>>

  defp cidr_contains?(%{version: 4, network: network, prefix: prefix}, ip) when tuple_size(ip) == 4 do
    if prefix >= 0 and prefix <= 32 do
      ip_int = :binary.decode_unsigned(ipv4_to_binary(ip))
      shift = 32 - prefix
      bsr(ip_int, shift) == bsr(network, shift)
    else
      false
    end
  end

  defp cidr_contains?(%{version: 6, network: network, prefix: prefix}, ip) when tuple_size(ip) == 8 do
    if prefix >= 0 and prefix <= 128 do
      ip_int = :binary.decode_unsigned(ipv6_to_binary(ip))
      shift = 128 - prefix
      bsr(ip_int, shift) == bsr(network, shift)
    else
      false
    end
  end

  defp cidr_contains?(_range, _ip), do: false

  defp cloudflare_ranges do
    case :persistent_term.get({__MODULE__, :cloudflare_ranges}, nil) do
      nil ->
        ranges = Enum.map(@cloudflare_cidrs, &parse_cidr!/1)
        :persistent_term.put({__MODULE__, :cloudflare_ranges}, ranges)
        ranges

      ranges ->
        ranges
    end
  end

  defp parse_cidr!(cidr) do
    [address, prefix_text] = String.split(cidr, "/", parts: 2)
    {:ok, ip} = parse_ip(address)
    prefix = String.to_integer(prefix_text)

    case ip do
      {a, b, c, d} ->
        %{version: 4, network: :binary.decode_unsigned(<<a, b, c, d>>), prefix: prefix}

      tuple when tuple_size(tuple) == 8 ->
        %{version: 6, network: :binary.decode_unsigned(ipv6_to_binary(tuple)), prefix: prefix}
    end
  end
end
