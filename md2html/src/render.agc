## The HTML of the blocks, in the layout of the CommonMark reference renderer. Every text is escaped.

import Ast from "ast"

def blocks(list: List[Ast.Block], options: Ast.Options) -> String
  out = Out(parts: [], newline: true)
  out = write_blocks(out, list, false, options)
  out.parts.join("")
end

## `&`, `<`, `>` and `"` as entities.
def escape(text: String) -> String
  text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;")
end

private

struct Out
  parts: List[String]
  # The output ends with a newline (or is empty).
  newline: Bool
end

def put(out: Out, text: String) -> Out
  return out if text.empty?

  out.with(parts: out.parts.push(text), newline: text.end_with?("\n"))
end

def cr(out: Out) -> Out
  return out if out.newline

  put(out, "\n")
end

def write_blocks(start: Out, list: List[Ast.Block], tight: Bool, options: Ast.Options) -> Out
  list.reduce(start) do |out, block| write_block(out, block, tight, options) end
end

def write_block(start: Out, block: Ast.Block, tight: Bool, options: Ast.Options) -> Out
  out = start
  case block
    Ast.Block.Paragraph(content) ->
      if tight
        write_inlines(out, content)
      else
        out = put(cr(out), open_tag("p", options))
        put(write_inlines(out, content), "</p>\n")
      end

    Ast.Block.Heading(level, content) ->
      tag = "h#{level}"
      out = put(cr(out), open_tag(tag, options))
      put(write_inlines(out, content), "</#{tag}>\n")
    Ast.Block.ThematicBreak -> put(cr(out), "<hr#{class_attr("hr", options)} />\n")
    Ast.Block.Code(info, text) ->
      out = put(cr(out), open_tag("pre", options))
      out = put(out, code_tag(info, options))
      put(put(out, escape(text)), "</code></pre>\n")
    Ast.Block.Quote(inner) ->
      out = put(cr(out), open_tag("blockquote", options) + "\n")
      out = write_blocks(out, inner, false, options)
      put(cr(out), "</blockquote>\n")
    Ast.Block.BulletList(is_tight, items) ->
      out = put(cr(out), open_tag("ul", options) + "\n")
      out = write_items(out, items, is_tight, options)
      put(cr(out), "</ul>\n")
    Ast.Block.OrderedList(first, is_tight, items) ->
      start_attr = ""
      if first != 1
        start_attr = " start=\"#{first}\""
      end

      out = put(cr(out), "<ol#{start_attr}#{class_attr("ol", options)}>\n")
      out = write_items(out, items, is_tight, options)
      put(cr(out), "</ol>\n")
  end
end

def write_items(start: Out, items: List[List[Ast.Block]], tight: Bool, options: Ast.Options) -> Out
  items.reduce(start) do |out, item|
    opened = put(cr(out), open_tag("li", options))
    put(write_blocks(opened, item, tight, options), "</li>\n")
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

def open_tag(tag: String, options: Ast.Options) -> String = "<#{tag}#{class_attr(tag, options)}>"

def class_attr(tag: String, options: Ast.Options) -> String
  name = options.classes.get(tag, "")
  return "" if name.empty?

  " class=\"#{escape(name)}\""
end

def code_tag(info: String, options: Ast.Options) -> String
  names: List[String] = []
  language = info.replace("\t", " ").split(" ")[0]
  if !language.empty?
    names = names.push("language-#{language}")
  end

  extra = options.classes.get("code", "")
  if !extra.empty?
    names = names.push(extra)
  end

  return "<code>" if names.empty?

  "<code class=\"#{escape(names.join(" "))}\">"
end
