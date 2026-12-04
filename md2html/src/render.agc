## The HTML of the blocks, in the layout of the CommonMark reference renderer (and of cmark-gfm for tables). Every
## text is escaped. Block quotes, list items and tables count toward the depth limit as in the parser, and one nested
## past it is left out, so a tree built by hand cannot nest the calls here past the stack.

import Ast from "ast"
import Url from "url"

def blocks(list: List[Ast.Block], options: Ast.Options) -> String
  ctx = Ctx(options: options, limit: Ast.depth_limit(options))
  out = write_blocks(Out(parts: [], newline: true), list, false, 0, ctx)
  out.parts.join("")
end

private

struct Out
  parts: List[String]
  # The output ends with a newline (or is empty).
  newline: Bool
end

struct Ctx
  options: Ast.Options
  limit: Int
end

# Inlines nest as deep as a hand-built tree wants, so they are written with a stack of work, not with calls.
enum Work
  Node(Ast.Inline)
  Raw(String)
end

struct Stack
  items: List[Work]
  count: Int
end

def escape(text: String) -> String
  text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;")
end

def put(out: Out, text: String) -> Out
  return out if text.empty?

  out.with(parts: out.parts.push(text), newline: text.end_with?("\n"))
end

def cr(out: Out) -> Out
  return out if out.newline

  put(out, "\n")
end

# `depth` is the number of block quotes and list items around `list`.
def write_blocks(start: Out, list: List[Ast.Block], tight: Bool, depth: Int, ctx: Ctx) -> Out
  list.reduce(start) do |out, block| write_block(out, block, tight, depth, ctx) end
end

def write_block(start: Out, block: Ast.Block, tight: Bool, depth: Int, ctx: Ctx) -> Out
  out = start
  case block
    Ast.Block.Paragraph(content) ->
      if tight
        write_inlines(out, content, ctx)
      else
        out = put(cr(out), open_tag("p", ctx))
        put(write_inlines(out, content, ctx), "</p>\n")
      end

    Ast.Block.Heading(level, content) ->
      tag = "h#{[[level, 1].max.unwrap_or(1), 6].min.unwrap_or(6)}"
      out = put(cr(out), open_tag(tag, ctx))
      put(write_inlines(out, content, ctx), "</#{tag}>\n")
    Ast.Block.ThematicBreak -> put(cr(out), "<hr#{class_attr("hr", ctx)} />\n")
    Ast.Block.Code(info, text) ->
      out = put(cr(out), open_tag("pre", ctx))
      out = put(out, code_tag(info, ctx))
      put(put(out, escape(text)), "</code></pre>\n")
    Ast.Block.Quote(inner) ->
      return out if depth >= ctx.limit

      out = put(cr(out), open_tag("blockquote", ctx) + "\n")
      out = write_blocks(out, inner, false, depth + 1, ctx)
      put(cr(out), "</blockquote>\n")
    Ast.Block.BulletList(is_tight, items) ->
      return out if depth >= ctx.limit

      out = put(cr(out), open_tag("ul", ctx) + "\n")
      out = write_items(out, items, is_tight, depth + 1, ctx)
      put(cr(out), "</ul>\n")
    Ast.Block.OrderedList(first, is_tight, items) ->
      return out if depth >= ctx.limit

      start_attr = ""
      if first != 1
        start_attr = " start=\"#{first}\""
      end

      out = put(cr(out), "<ol#{start_attr}#{class_attr("ol", ctx)}>\n")
      out = write_items(out, items, is_tight, depth + 1, ctx)
      put(cr(out), "</ol>\n")
    Ast.Block.Table(aligns, header, rows) ->
      return out if depth >= ctx.limit

      out = put(cr(out), open_tag("table", ctx) + "\n" + open_tag("thead", ctx) + "\n")
      out = put(write_row(out, "th", aligns, header, ctx), "</thead>\n")
      if !rows.empty?
        out = put(out, open_tag("tbody", ctx) + "\n")
        out = put(rows.reduce(out) do |acc, row| write_row(acc, "td", aligns, row, ctx) end, "</tbody>\n")
      end

      put(out, "</table>\n")
  end
end

# A row holds a cell for each column at most; a shorter one, from a tree built by hand, is written as it is.
def write_row(start: Out, tag: String, aligns: List[Ast.Align], cells: List[List[Ast.Inline]], ctx: Ctx) -> Out
  out = put(start, open_tag("tr", ctx) + "\n")
  i = 0
  for cell in cells.take(aligns.size)
    out = put(out, "<#{tag}#{align_attr(aligns[i])}#{class_attr(tag, ctx)}>")
    out = put(write_inlines(out, cell, ctx), "</#{tag}>\n")
    i += 1
  end

  put(out, "</tr>\n")
end

# The `align` attribute, as cmark-gfm writes it: a `style` attribute would need a CSP that allows inline styles.
def align_attr(align: Ast.Align) -> String
  case align
    Ast.Align.Default -> ""
    Ast.Align.Left -> " align=\"left\""
    Ast.Align.Center -> " align=\"center\""
    Ast.Align.Right -> " align=\"right\""
  end
end

def write_items(start: Out, items: List[List[Ast.Block]], tight: Bool, depth: Int, ctx: Ctx) -> Out
  items.reduce(start) do |out, item|
    opened = put(cr(out), open_tag("li", ctx))
    put(write_blocks(opened, item, tight, depth, ctx), "</li>\n")
  end
end

def write_inlines(start: Out, list: List[Ast.Inline], ctx: Ctx) -> Out
  out = start
  stack = push_all(Stack(items: [], count: 0), list)
  while stack.count > 0
    w = stack.items[stack.count - 1]
    stack = stack.with(count: stack.count - 1)
    case w
      Work.Raw(text) -> out = put(out, text)
      Work.Node(inline) ->
        case inline
          Ast.Inline.Text(text) -> out = put(out, escape(text))
          Ast.Inline.Code(text) -> out = put(out, "#{open_tag("code", ctx)}#{escape(text)}</code>")
          Ast.Inline.SoftBreak -> out = put(out, "\n")
          Ast.Inline.HardBreak -> out = put(out, "<br#{class_attr("br", ctx)} />\n")
          Ast.Inline.Emphasis(inner) ->
            out = put(out, open_tag("em", ctx))
            stack = push_all(push(stack, Work.Raw("</em>")), inner)
          Ast.Inline.Strong(inner) ->
            out = put(out, open_tag("strong", ctx))
            stack = push_all(push(stack, Work.Raw("</strong>")), inner)
          Ast.Inline.Link(dest, title, inner) ->
            if Url.link?(dest)
              out = put(out, link_tag(dest, title, ctx))
              stack = push(stack, Work.Raw("</a>"))
            end

            stack = push_all(stack, inner)
          Ast.Inline.Image(source, title, inner) ->
            if ctx.options.images and Url.image?(source)
              out = put(out, image_tag(source, title, inner, ctx))
            else
              stack = push_all(stack, inner)
            end
        end
    end
  end

  out
end

# The stack with `list` on top, its first item last, so it is taken first.
def push_all(stack: Stack, list: List[Ast.Inline]) -> Stack
  list.reverse.reduce(stack) do |acc, inline| push(acc, Work.Node(inline)) end
end

# A slot past `count` is free: taking an item copies nothing.
def push(stack: Stack, w: Work) -> Stack
  return stack.with(items: stack.items.set(stack.count, w), count: stack.count + 1) if stack.count < stack.items.size

  stack.with(items: stack.items.push(w), count: stack.count + 1)
end

def link_tag(dest: String, title: String, ctx: Ctx) -> String
  attrs = " href=\"#{escape(Url.normalize(dest))}\""
  if !title.empty?
    attrs += " title=\"#{escape(title)}\""
  end

  if !ctx.options.rel.empty?
    attrs += " rel=\"#{escape(ctx.options.rel)}\""
  end

  "<a#{attrs}#{class_attr("a", ctx)}>"
end

def image_tag(source: String, title: String, inner: List[Ast.Inline], ctx: Ctx) -> String
  attrs = " src=\"#{escape(Url.normalize(source))}\" alt=\"#{escape(plain(inner))}\""
  if !title.empty?
    attrs += " title=\"#{escape(title)}\""
  end

  "<img#{attrs}#{class_attr("img", ctx)} />"
end

# The text of inlines without their markup, for the `alt` of an image.
def plain(list: List[Ast.Inline]) -> String
  parts: List[String] = []
  stack = push_all(Stack(items: [], count: 0), list)
  while stack.count > 0
    w = stack.items[stack.count - 1]
    stack = stack.with(count: stack.count - 1)
    case w
      Work.Raw(_) -> nil
      Work.Node(inline) ->
        case inline
          Ast.Inline.Text(text) -> parts = parts.push(text)
          Ast.Inline.Code(text) -> parts = parts.push(text)
          Ast.Inline.SoftBreak, Ast.Inline.HardBreak -> parts = parts.push("\n")
          Ast.Inline.Emphasis(inner) -> stack = push_all(stack, inner)
          Ast.Inline.Strong(inner) -> stack = push_all(stack, inner)
          Ast.Inline.Link(_, _, inner) -> stack = push_all(stack, inner)
          Ast.Inline.Image(_, _, inner) -> stack = push_all(stack, inner)
        end
    end
  end

  parts.join("")
end

def open_tag(tag: String, ctx: Ctx) -> String = "<#{tag}#{class_attr(tag, ctx)}>"

def class_attr(tag: String, ctx: Ctx) -> String
  name = ctx.options.classes.get(tag, "")
  return "" if name.empty?

  " class=\"#{escape(name)}\""
end

def code_tag(info: String, ctx: Ctx) -> String
  names: List[String] = []
  language = info.replace("\t", " ").split(" ")[0]
  if !language.empty?
    names = names.push("language-#{language}")
  end

  extra = ctx.options.classes.get("code", "")
  if !extra.empty?
    names = names.push(extra)
  end

  return "<code>" if names.empty?

  "<code class=\"#{escape(names.join(" "))}\">"
end
