defmodule MiseWeb.MarkdownTest do
  use ExUnit.Case, async: true

  alias MiseWeb.Markdown

  defp html(source), do: Phoenix.HTML.safe_to_string(Markdown.to_html(source))

  test "renders headings, paragraphs, emphasis, code and links" do
    result =
      html(
        "# Heading\n\nHello **bold** and *italic* with `code` and [link](https://example.com)."
      )

    assert result =~ "<h2>Heading</h2>"
    assert result =~ "<strong>bold</strong>"
    assert result =~ "<em>italic</em>"
    assert result =~ "<code>code</code>"
    assert result =~ ~s(<a href="https://example.com">link</a>)
  end

  test "renders lists, blockquotes, code fences and horizontal rules" do
    result =
      html("""
      - one
      - two

      1. first
      2. second

      > quoted **line**

      ```elixir
      IO.puts("hi")
      ```

      ---
      """)

    assert result =~ "<ul><li>one</li><li>two</li></ul>"
    assert result =~ "<ol><li>first</li><li>second</li></ol>"
    assert result =~ "<blockquote><p>quoted <strong>line</strong></p></blockquote>"
    assert result =~ "<pre><code>IO.puts(&quot;hi&quot;)</code></pre>"
    assert result =~ "<hr />"
  end

  test "renders pipe tables with alignment" do
    result =
      html("""
      | Ingredient | Amount | Notes |
      | :--- | ---: | :---: |
      | Onion | 1 | **diced** |
      | Carrot | 2 | sliced |
      """)

    assert result =~ "<table>"
    assert result =~ ~s(<th>Ingredient</th>)
    assert result =~ ~s(<th class="text-right">Amount</th>)
    assert result =~ ~s(<th class="text-center">Notes</th>)

    assert result =~
             ~s(<td>Onion</td><td class="text-right">1</td><td class="text-center"><strong>diced</strong></td>)
  end

  test "escapes raw HTML and rejects dangerous link schemes" do
    source = "<script>alert(\"x\")</script>\n\n[click](javascript:alert(1))"
    result = html(source)

    refute result =~ "<script>"
    assert result =~ "&lt;script&gt;"
    refute result =~ "javascript:"
    refute result =~ "<a href=\"javascript"
  end

  test "rejects protocol-relative and backslash link targets" do
    source = "[bad](//evil.example/x) [bad2](/\\evil.example) [ok](/recipes)"
    result = html(source)

    refute result =~ "href=\"//evil.example"
    refute result =~ "href=\"/\\evil.example"
    assert result =~ ~s(<a href="/recipes">ok</a>)
  end

  test "renders inline markdown for instruction steps" do
    result = Phoenix.HTML.safe_to_string(Markdown.inline_to_html("Simmer **gently** `now`"))

    assert result == "Simmer <strong>gently</strong> <code>now</code>"
  end

  test "plain_text strips markdown for card excerpts" do
    assert Markdown.plain_text("# Intro\n\n**Weeknight** [recipes](https://example.com).") ==
             "Intro Weeknight recipes."

    assert Markdown.plain_text("   ") == nil
  end

  test "handles nil, non-binary and empty inputs" do
    assert Phoenix.HTML.safe_to_string(Markdown.to_html(nil)) == ""
    assert Phoenix.HTML.safe_to_string(Markdown.to_html(123)) == ""
    assert Phoenix.HTML.safe_to_string(Markdown.to_html("")) == ""
    assert Phoenix.HTML.safe_to_string(Markdown.inline_to_html(nil)) == ""
    assert Phoenix.HTML.safe_to_string(Markdown.inline_to_html(123)) == ""
    assert Markdown.plain_text(nil) == nil
    assert Markdown.plain_text(123) == nil
  end

  test "renders malformed block structures without crashing" do
    assert html("```\nunterminated code") =~ "<pre><code>unterminated code</code></pre>"
    assert html("> trailing quote") =~ "<blockquote>"
    assert html("one\ntwo\n# heading") =~ "<p>one<br />two</p>"
    assert html("one\n- item") =~ "<p>one</p>"
  end

  test "renders images and malformed emphasis tokens safely" do
    assert html("![dish](https://example.com/dish.png)") =~
             ~s(<img src="https://example.com/dish.png" alt="dish" loading="lazy" />)

    unsafe = html("![dish](javascript:alert(1))")
    refute unsafe =~ "<img"
    assert unsafe =~ "dish"

    assert html("**unclosed") =~ "**unclosed"
    assert html("__unclosed") =~ "__unclosed"
    assert html("__strong__") =~ "<strong>strong</strong>"
    assert html("_em_") =~ "<em>em</em>"
    assert html("unclosed _underline") =~ "unclosed _underline"
  end
end
