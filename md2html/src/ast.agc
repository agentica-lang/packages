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
  ## A code span: its text, written as it is.
  Code(String)
  ## A line break in the source, written as a newline.
  SoftBreak
  ## A line break kept in the output, written as `<br />`.
  HardBreak
  Emphasis(List[Inline])
  Strong(List[Inline])
  ## The destination, the title (empty for none) and the text.
  Link(String, String, List[Inline])
  ## The source, the title (empty for none) and the description, written as the `alt` text.
  Image(String, String, List[Inline])
end

## How a text is read and written. `classes` maps a tag name (`p`, `h1`, `ul`, `li`, `pre`, `code`, `a`, `img`, ...)
## to the `class` attribute of that element. `rel` is the `rel` attribute of every link, none when empty. `images`
## writes images; without it an image is its description, as text. `max_depth` bounds the nesting of block quotes and
## list items, and on its own the nesting of emphasis and links, from 1 to 1000: a marker past it is text, and `render`
## leaves out a block quote or list nested past it.
struct Options
  classes: Map[String, String] = {}
  rel: String = "nofollow"
  images: Bool = false
  max_depth: Int = 32
end

## `max_depth` held to 1 to 1000: each level takes a few nested calls of `render`, and calls nest 10,000 deep at most.
def depth_limit(options: Options) -> Int
  return 1 if options.max_depth < 1
  return MAX_DEPTH if options.max_depth > MAX_DEPTH

  options.max_depth
end

private

MAX_DEPTH = 1000
