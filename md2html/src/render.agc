## The HTML of the blocks, in the layout of the CommonMark reference renderer. Every text is escaped. Block quotes and
## list items count toward the depth limit as in the parser, and one nested past it is left out, so a tree built by
## hand cannot nest the calls here past the stack.

import Ast from "ast"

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
        write_inlines(out, content)
      else
        out = put(cr(out), open_tag("p", ctx))
        put(write_inlines(out, content), "</p>\n")
      end

    Ast.Block.Heading(level, content) ->
      tag = "h#{[[level, 1].max.unwrap_or(1), 6].min.unwrap_or(6)}"
      out = put(cr(out), open_tag(tag, ctx))
      put(write_inlines(out, content), "</#{tag}>\n")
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
  end
end

def write_items(start: Out, items: List[List[Ast.Block]], tight: Bool, depth: Int, ctx: Ctx) -> Out
  items.reduce(start) do |out, item|
    opened = put(cr(out), open_tag("li", ctx))
    put(write_blocks(opened, item, tight, depth, ctx), "</li>\n")
  end
end

def write_inlines(start: Out, list: List[Ast.Inline]) -> Out
  list.reduce(start) do |out, inline|
    case inline
      Ast.Inline.Text(text) -> put(out, escape(text))
      Ast.Inline.SoftBreak -> put(out, "\n")
    end
  end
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
