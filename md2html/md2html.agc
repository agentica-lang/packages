## Markdown to safe HTML. `Md2html.to_html` reads a CommonMark subset and writes HTML in which every text is escaped
## and raw HTML is shown as text, so the output can go in a page as it is. `Md2html.parse` gives the tree, which an app
## may walk or change, and `Md2html.render` writes it.

import Ast from "src/ast"
import Blocks from "src/blocks"
import Render from "src/render"

export Ast.Block
export Ast.Inline
export Ast.Options

## The HTML of the Markdown `text`.
def to_html(text: String, options: Ast.Options = Ast.Options()) -> String = render(parse(text, options), options)

## The blocks of the Markdown `text`.
def parse(text: String, options: Ast.Options = Ast.Options()) -> List[Ast.Block]
  Blocks.parse(text, [[options.max_depth, 1].max.unwrap!, MAX_DEPTH].min.unwrap!)
end

## The HTML of `blocks`.
def render(blocks: List[Ast.Block], options: Ast.Options = Ast.Options()) -> String = Render.blocks(blocks, options)

private

MAX_DEPTH = 1000
