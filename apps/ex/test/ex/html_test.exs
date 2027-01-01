defmodule Ex.HtmlTest do
  use ExUnit.Case, async: true

  alias Ex.Html

  test "strips tags and decodes entities" do
    html = "<h1>Hello &amp; welcome</h1><p>Use <code>&lt;crate&gt;</code>.</p>"
    text = Html.html_to_text(html)

    assert text =~ "Hello & welcome"
    assert text =~ "Use <crate>."
    refute text =~ "<h1>"
  end

  test "removes scripts and styles" do
    html = "<style>.x { color: red; }</style><script>alert(1)</script><p>Safe</p>"
    assert String.trim(Html.html_to_text(html)) == "Safe"
  end

  test "handles unknown and unterminated entities" do
    text = Html.html_to_text("a &unknown; b &amp c")
    assert text =~ "&unknown;"
    assert text =~ "&amp c"
  end

  test "decodes numeric entities" do
    assert Html.html_to_text("&#65;&#x42;&#X43;") == "ABC"
    assert Html.html_to_text("&copy; 2026") == "© 2026"
  end

  test "truncates on character boundaries" do
    assert {"hé", true} = Html.truncate_chars("héllo", 2)
    assert {"héllo", false} = Html.truncate_chars("héllo", 5)
    assert {"", true} = Html.truncate_chars("abc", 0)
    assert {"😀", false} = Html.truncate_chars("😀", 1)
  end

  test "extracts main html when present" do
    html = "<nav>noise</nav><main class=\"x\">content</main><script>no</script>"
    assert Html.extract_main_html(html) == "content"
    assert Html.extract_main_html("<p>all</p>") == "<p>all</p>"
  end
end
