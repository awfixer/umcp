defmodule Ex.Html do
  @moduledoc """
  Minimal HTML-to-text conversion and Unicode-aware truncation.
  """

  @block_tags ~w(br p div li tr h1 h2 h3 h4 h5 h6 pre blockquote section article header footer hr)

  @entities %{
    "amp" => "&",
    "lt" => "<",
    "gt" => ">",
    "quot" => "\"",
    "apos" => "'",
    "#39" => "'",
    "nbsp" => " ",
    "mdash" => "—",
    "ndash" => "–",
    "hellip" => "…",
    "rsquo" => "’",
    "lsquo" => "‘",
    "ldquo" => "“",
    "rdquo" => "”",
    "copy" => "©",
    "reg" => "®",
    "trade" => "™",
    "bull" => "•",
    "middot" => "·",
    "deg" => "°",
    "plusmn" => "±",
    "times" => "×",
    "divide" => "÷",
    "euro" => "€",
    "pound" => "£",
    "yen" => "¥",
    "cent" => "¢",
    "sect" => "§",
    "para" => "¶",
    "laquo" => "«",
    "raquo" => "»",
    "larr" => "←",
    "rarr" => "→",
    "uarr" => "↑",
    "darr" => "↓",
    "harr" => "↔",
    "le" => "≤",
    "ge" => "≥",
    "ne" => "≠"
  }

  @doc """
  Convert an HTML fragment into readable plain text.

  Tags are stripped, `script` and `style` contents are removed, block-level
  tags introduce line breaks, and common named and numeric HTML entities are
  decoded. Whitespace is collapsed within lines and trailing blank lines are
  removed.
  """
  @spec html_to_text(String.t()) :: String.t()
  def html_to_text(html) when is_binary(html) do
    {parts, _skip} = scan(html, [], nil)

    parts
    |> Enum.reverse()
    |> IO.iodata_to_binary()
    |> normalize_lines()
  end

  @doc """
  Extract the `<main>` portion of a documentation page when present.
  """
  @spec extract_main_html(String.t()) :: String.t()
  def extract_main_html(html) when is_binary(html) do
    case Regex.run(~r/<main(?:\s[^>]*)?>(.*?)(?:<\/main>|\z)/is, html, capture: :all_but_first) do
      [main] -> main
      _ -> html
    end
  end

  @doc """
  Remove ExDoc chrome (search bar, screen-reader-only labels, and bottom
  actions) from hexdocs.pm HTML before converting it to text.
  """
  @spec extract_exdoc_content(String.t()) :: String.t()
  def extract_exdoc_content(html) when is_binary(html) do
    html
    |> then(fn content ->
      Regex.replace(~r/<div class="top-search">.*?(?=<div id="top-content">)/s, content, "")
    end)
    |> then(fn content ->
      Regex.replace(~r/<span class="sr-only">.*?<\/span>/s, content, "")
    end)
    |> then(fn content ->
      Regex.replace(~r/<div class="bottom-actions"[^>]*>.*?<\/div>\s*<\/div>/s, content, "")
    end)
  end

  @doc """
  Truncate text to at most `max_chars` Unicode scalar values.

  Returns `{text, truncated?}`.
  """
  @spec truncate_chars(String.t(), non_neg_integer()) :: {String.t(), boolean()}
  def truncate_chars(text, max_chars) when is_binary(text) and is_integer(max_chars) and max_chars >= 0 do
    {acc, rest} = take_codepoints(text, max_chars, [])

    truncated? =
      case rest do
        "" -> false
        <<_::utf8, _::binary>> -> true
        _ -> false
      end

    {IO.iodata_to_binary(Enum.reverse(acc)), truncated?}
  end

  defp take_codepoints(rest, 0, acc), do: {acc, rest}

  defp take_codepoints(<<char::utf8, rest::binary>>, remaining, acc) do
    take_codepoints(rest, remaining - 1, [<<char::utf8>> | acc])
  end

  defp take_codepoints("", _remaining, acc), do: {acc, ""}

  defp scan("", acc, _skip), do: {acc, nil}

  defp scan(<<"<", rest::binary>>, acc, skip) do
    {tag, after_tag} = read_tag(rest, [])
    {name, closing?} = tag_info(tag)

    cond do
      skip != nil ->
        if closing? and skip == name do
          scan(after_tag, acc, nil)
        else
          scan(after_tag, acc, skip)
        end

      not closing? and name in ["script", "style"] ->
        scan(after_tag, acc, name)

      name in @block_tags ->
        scan(after_tag, ["\n" | acc], skip)

      true ->
        scan(after_tag, acc, skip)
    end
  end

  defp scan(<<_char::utf8, rest::binary>>, acc, skip) when skip != nil do
    scan(rest, acc, skip)
  end

  defp scan(<<"&", rest::binary>>, acc, skip) do
    {entity, terminated?, after_entity} = read_entity(rest, [])

    decoded =
      if terminated? do
        decode_entity(entity) || ["&", entity, ";"]
      else
        ["&", entity]
      end

    scan(after_entity, [decoded | acc], skip)
  end

  defp scan(<<char::utf8, rest::binary>>, acc, skip) do
    scan(rest, [<<char::utf8>> | acc], skip)
  end

  defp read_tag("", acc), do: {acc |> Enum.reverse() |> IO.iodata_to_binary(), ""}

  defp read_tag(<<">", rest::binary>>, acc),
    do: {acc |> Enum.reverse() |> IO.iodata_to_binary(), rest}

  defp read_tag(<<char::utf8, rest::binary>>, acc) when length(acc) < 128 do
    read_tag(rest, [<<char::utf8>> | acc])
  end

  defp read_tag(<<_char::utf8, rest::binary>>, acc), do: read_tag(rest, acc)

  defp tag_info(tag) do
    trimmed = String.trim(tag)
    closing? = String.starts_with?(trimmed, "/")

    name =
      trimmed
      |> String.trim_leading("/")
      |> String.split(~r/[\s\/]/, parts: 2)
      |> List.first()
      |> Kernel.||("")
      |> String.downcase()

    {name, closing?}
  end

  defp read_entity("", acc), do: {acc |> Enum.reverse() |> IO.iodata_to_binary(), false, ""}

  defp read_entity(<<";", rest::binary>>, acc) do
    {acc |> Enum.reverse() |> IO.iodata_to_binary(), true, rest}
  end

  defp read_entity(rest, acc) when length(acc) >= 10 do
    {acc |> Enum.reverse() |> IO.iodata_to_binary(), false, rest}
  end

  defp read_entity(<<char::utf8, rest::binary>>, acc) do
    read_entity(rest, [<<char::utf8>> | acc])
  end

  defp decode_entity(entity) do
    case Map.fetch(@entities, entity) do
      {:ok, value} ->
        value

      :error ->
        decode_numeric_entity(entity)
    end
  end

  defp decode_numeric_entity("#x" <> hex), do: parse_codepoint(hex, 16)
  defp decode_numeric_entity("#X" <> hex), do: parse_codepoint(hex, 16)
  defp decode_numeric_entity("#" <> decimal), do: parse_codepoint(decimal, 10)
  defp decode_numeric_entity(_), do: nil

  defp parse_codepoint(digits, base) do
    case Integer.parse(digits, base) do
      {codepoint, ""}
      when codepoint > 0 and codepoint <= 0x10FFFF and not (codepoint in 0xD800..0xDFFF) ->
        <<codepoint::utf8>>

      _ ->
        nil
    end
  end

  defp normalize_lines(raw) do
    raw
    |> String.split(~r/\r\n|\n|\r/)
    |> Enum.reduce([], fn line, acc ->
      collapsed =
        line
        |> String.split(~r/\s+/, trim: true)
        |> Enum.join(" ")

      cond do
        collapsed == "" and acc != [] and hd(acc) != "" -> ["" | acc]
        collapsed == "" -> acc
        true -> [collapsed | acc]
      end
    end)
    |> Enum.reverse()
    |> drop_trailing_blank()
    |> Enum.join("\n")
  end

  defp drop_trailing_blank(lines) do
    lines
    |> Enum.reverse()
    |> Enum.drop_while(&(&1 == ""))
    |> Enum.reverse()
  end
end
