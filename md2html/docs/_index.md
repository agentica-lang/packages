---
title: md2html
description: Markdown to safe HTML. A CommonMark subset read into a public tree, written as HTML with every text escaped and no raw HTML passed through.
category: Data formats
keywords: [markdown, commonmark, html, sanitize, render]
---

`md2html` turns Markdown into HTML that can go in a page as it is, such as the posts and comments of a forum. It reads a subset of [CommonMark](https://spec.commonmark.org/0.31.2/) into a tree that an app may walk or change, and writes the tree as HTML. It is written in Agentica, with no C.

The output is safe by default: every text is escaped, raw HTML is shown as text and never passed through, the nesting of block quotes and list items stops at a depth limit, and the work grows in step with the text, whatever it holds.

This version reads the blocks: paragraphs, headings, code blocks, block quotes and lists. The text inside them is plain text for now; emphasis, code spans, links and line breaks come in the next version.

## Install

The package is not released yet. Once it is, add it in a project with an `agentica.toml`, with its prefixed tag and its folder as `--subdir`:

```sh
agentica add md2html agentica-lang/packages --tag md2html-0.1.0 --subdir md2html
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
md2html = { git = "https://github.com/agentica-lang/packages", tag = "md2html-0.1.0", subdir = "md2html" }
```

## Example

```agentica
import Md2html from "pkg/md2html/md2html"

def main() -> Void
  puts(Md2html.to_html("# Hello\n\n- one <b>\n- two\n").strip)
end
```

```output
<h1>Hello</h1>
<ul>
<li>one &lt;b&gt;</li>
<li>two</li>
</ul>
```

## What it reads

The blocks of CommonMark: paragraphs, ATX headings (`# Title`) and setext headings (a line of `=` or `-` under the text), thematic breaks (`***`, `---`, `___`), indented code blocks and fenced code blocks (`` ``` `` or `~~~`, with an info string whose first word becomes the class `language-WORD`), block quotes, and bullet and ordered lists, nested, tight or loose. Tabs count to the next multiple of 4 columns, as the spec says.

The examples of the CommonMark spec for these sections pass, byte for byte, except those that need what is left out below.

## What is left out

- Raw HTML: an HTML block or tag is text, escaped (`<b>` is written `&lt;b&gt;`).
- Link reference definitions (`[ref]: /url`): they are text.
- Inline syntax: emphasis, strong emphasis, code spans, links, autolinks, images, backslash escapes, entities and hard line breaks are not read yet; the text is written as it is, escaped.

## Untrusted text

`to_html` is made for text that users write. Every text and every class is escaped (`&`, `<`, `>` and `"`), so the output has no tag or attribute that the text did not get from md2html. Entities are text too: `&lt;` in the Markdown is written `&amp;lt;`.

A block quote or list item past `max_depth` (32 by default) is text, so a deep text cannot build a deep tree or deep HTML. `render` holds to the same limit for a tree built by hand: a block quote or a list nested past it is left out, so no tree can nest its calls past the stack.

Each line is read once, and the work of a line is bound by its characters, however deep the text nests, so a long or hostile text takes work in step with its size. The tests check it with texts of 100,000 nested markers, long lines and many lines, and check that three times the text takes less than 3.5 times the work.

## API

### `Md2html.to_html(text, options = Options()) -> String`

The HTML of the Markdown `text`, the same as `render(parse(text, options), options)`. It never fails: any text is Markdown.

```agentica
import Md2html from "pkg/md2html/md2html"

def main() -> Void
  puts(Md2html.to_html("> <script>alert(1)</script>").strip)
end
```

```output
<blockquote>
<p>&lt;script&gt;alert(1)&lt;/script&gt;</p>
</blockquote>
```

### `Md2html.parse(text, options = Options()) -> List[Block]`

The blocks of the Markdown `text`. Only `max_depth` of the options counts here.

```agentica
import Md2html from "pkg/md2html/md2html"

def main() -> Void
  puts(Md2html.parse("## Title\n\ntext\n"))
end
```

```output
[Block.Heading(2, [Inline.Text("Title")]), Block.Paragraph([Inline.Text("text")])]
```

### `Md2html.render(blocks, options = Options()) -> String`

The HTML of `blocks`, which may come from `parse` or be built by hand. Each block ends with a newline. A block quote or a list nested past `max_depth` is left out, and a heading level below 1 or above 6 is written as 1 or 6.

```agentica
import Md2html from "pkg/md2html/md2html"

def main() -> Void
  blocks = [Md2html.Block.Heading(2, [Md2html.Inline.Text("Fish & chips")]), Md2html.Block.ThematicBreak]
  puts(Md2html.render(blocks).strip)
end
```

```output
<h2>Fish &amp; chips</h2>
<hr />
```

### `Md2html.Options`

How a text is read and written:

- `classes: Map[String, String] = {}` maps a tag name (`p`, `h1` to `h6`, `hr`, `pre`, `code`, `blockquote`, `ul`, `ol`, `li`) to the `class` attribute of that element, so an app can style the output. A code block with an info string puts its `language-WORD` class first. A paragraph of a tight list has no `<p>`, so it takes no class.
- `max_depth: Int = 32` bounds the nesting of block quotes and list items, counted together. A marker past it is text, and `render` leaves out a block quote or list nested past it. A value below 1 counts as 1, and one above 1000 as 1000.

```agentica
import Md2html from "pkg/md2html/md2html"

def main() -> Void
  options = Md2html.Options(classes: {"p": "body", "blockquote": "quote"})
  puts(Md2html.to_html("> said", options).strip)
end
```

```output
<blockquote class="quote">
<p class="body">said</p>
</blockquote>
```

### `Md2html.Block`

A block of the document:

- `Paragraph(List[Inline])`
- `Heading(Int, List[Inline])`: the level, 1 to 6, and the text.
- `ThematicBreak`
- `Code(String, String)`: the info string (empty for an indented code block) and the text, each line ending with a newline.
- `Quote(List[Block])`
- `BulletList(Bool, List[List[Block]])`: tight or not, and the blocks of each item. In a tight list the paragraphs of the items have no `<p>`.
- `OrderedList(Int, Bool, List[List[Block]])`: the start number, tight or not, and the blocks of each item.

### `Md2html.Inline`

A piece of text inside a paragraph or a heading:

- `Text(String)`: text, escaped when written.
- `SoftBreak`: a line break of the source, written as a newline.
