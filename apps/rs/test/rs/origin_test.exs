defmodule Rs.OriginTest do
  use ExUnit.Case, async: true

  alias Rs.Origin

  defp ipv4(a, b, c, d), do: {a, b, c, d}

  test "allows loopback and cloudflare ranges" do
    assert Origin.is_cloudflare_ip?(ipv4(104, 16, 1, 1))
    assert Origin.is_cloudflare_ip?(ipv4(172, 64, 0, 1))
    assert Origin.is_cloudflare_ip?("2606:4700::1")
    refute Origin.is_cloudflare_ip?(ipv4(192, 0, 2, 1))
    refute Origin.is_cloudflare_ip?(ipv4(8, 8, 8, 8))
  end

  test "requires secret when configured" do
    cloudflare = ipv4(104, 16, 1, 1)
    assert Origin.authorize(cloudflare, "s3cret", "s3cret")
    refute Origin.authorize(cloudflare, "wrong", "s3cret")
    refute Origin.authorize(cloudflare, nil, "s3cret")
    refute Origin.authorize(ipv4(8, 8, 8, 8), "s3cret", "s3cret")
  end

  test "without secret only loopback is allowed" do
    assert Origin.authorize(ipv4(127, 0, 0, 1), nil, nil)
    refute Origin.authorize(ipv4(104, 16, 1, 1), nil, nil)
  end

  test "loopback still requires the secret when one is configured" do
    refute Origin.authorize(ipv4(127, 0, 0, 1), nil, "s3cret")
    assert Origin.authorize(ipv4(127, 0, 0, 1), "s3cret", "s3cret")
  end

  test "handles ipv4-mapped ipv6 addresses" do
    assert Origin.is_cloudflare_ip?({0, 0, 0, 0, 0, 0xFFFF, 0x6810, 0x0101})
    assert Origin.is_loopback_ip?("::ffff:127.0.0.1")
  end
end
