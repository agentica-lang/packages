## The inline content of a paragraph or a heading: for now text and line breaks only. The spaces at the end of a line
## go, as CommonMark says.

import Ast from "ast"

def parse(text: String) -> List[Ast.Inline]
  out: List[Ast.Inline] = []
  first = true
  for line in text.split("\n")
    if !first
      out = out.push(Ast.Inline.SoftBreak)
    end

    first = false
    kept = strip_end(line)
    if !kept.empty?
      out = out.push(Ast.Inline.Text(kept))
    end
  end

  out
end

private

def strip_end(line: String) -> String
  i = line.length
  while i > 0 and (line.at(i - 1) == " " or line.at(i - 1) == "\t")
    i -= 1
  end

  line.slice(0, i)
end
