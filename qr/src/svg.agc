## The squares of a code as SVG: a light field and one path, with no script, style or reference.

## The document of `rows`, one unit for a square, with `border` units of light field on each side.
def document(rows: List[List[Bool]], border: Int) -> String
  side = rows.size + 2 * border
  lines = (0...rows.size).map(->(y) { row_path(rows[y], border, y + border) })
  (
    "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 #{side} #{side}\" shape-rendering=\"crispEdges\">" +
    "<rect width=\"#{side}\" height=\"#{side}\" fill=\"#fff\"/>" +
    "<path stroke=\"#000\" d=\"#{lines.join("")}\"/></svg>"
  )
end

private

# The runs of dark squares of a row, each a horizontal stroke one unit wide along the middle of the row. The first one
# moves to its place (`M`), and each of the others on from the end of the one before (`m`).
def row_path(row: List[Bool], border: Int, y: Int) -> String
  strokes: List[String] = []
  start = -1
  drawn_to = -1
  for x in 0..row.size
    if x < row.size and row[x]
      if start < 0
        start = x
      end
    elsif start >= 0
      if drawn_to < 0
        strokes = strokes.push("M#{start + border} #{y}.5h#{x - start}")
      else
        strokes = strokes.push("m#{start - drawn_to} 0h#{x - start}")
      end

      drawn_to = x
      start = -1
    end
  end

  strokes.join("")
end
