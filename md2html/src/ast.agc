## The tree that `Md2html.parse` builds and `Md2html.render` writes, and the options of both.

## A block of the document.
enum Block
  Paragraph(List[Inline])
  ## The level, 1 to 6, and the text.
  Heading(Int, List[Inline])
  ThematicBreak
  ## The info string (empty for an indented block) and the text, each line ending with a newline.
  Code(String, String)
  Quote(List[Block])
  ## Tight or not, and the blocks of each item.
  BulletList(Bool, List[List[Block]])
  ## The start number, tight or not, and the blocks of each item.
  OrderedList(Int, Bool, List[List[Block]])
end

## A piece of text inside a block.
enum Inline
  Text(String)
  ## A line break in the source, written as a newline.
  SoftBreak
end

## How a text is read and written. `classes` maps a tag name (`p`, `h1`, `ul`, `li`, `pre`, `code`, ...) to the
## `class` attribute of that element. `max_depth` bounds the nesting of block quotes and list items, from 1 to 1000; a
## marker past it is text.
struct Options
  classes: Map[String, String] = {}
  max_depth: Int = 32
end
