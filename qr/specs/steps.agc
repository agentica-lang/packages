## The steps of `qr.feature`. The package runs in the step itself.

import BDD from "std/bdd"
import Qr from "../src/qr"
import Regex from "std/regex"

def main() -> Void
  BDD.run([
    BDD.step("I encode {int} bytes at level {string}", &encode_bytes),
    BDD.step("I encode the text {string}", &encode_text),
    BDD.step("I encode the text {string} at level {string}", &encode_at_level),
    BDD.step("the code is of level H and version {int}", &check_level),
    BDD.step("no inherited style can widen, cap or dash the strokes, or outline the field", &check_shapes),
    BDD.step("the picture without a title is an image with no name", &check_untitled),
    BDD.step("the picture titled {string} is an image named {string}", &check_titled),
    BDD.step("I draw it with a border of {int}", &draw),
    BDD.step("the code has version {int} and {int} squares on each side", &check_size),
    BDD.step("encoding {int} bytes at level {string} is a {string} error that names {int}", &check_too_long),
    BDD.step("the squares are those of the file {string}", &check_file),
    BDD.step("the code is the one of its {int} UTF-8 bytes at level M", &check_utf8),
    BDD.step("the picture is {int} units on each side", &check_side),
    BDD.step("the dark units of the path are the dark squares, moved by {int}", &check_path),
    BDD.step("the picture has no script, style or outside reference", &check_self_contained),
    BDD.step("the picture drawn without a border argument is the one with a border of {int}", &check_default_border),
    BDD.step("drawing with a border of {int} is an argument error", &check_bad_border),
  ])
end

private

TEXT = "text"
BYTES = "bytes"
LEVEL = "level"
BORDER = "border"
# One command of the path: a move, to a place or on from the end of the last stroke, and a stroke of one row.
STROKE = /([Mm])(\d+) (\d+)(?:\.5)?h(\d+)/

def filled(count: Int) -> Bytes = List.repeat("x", count).join("").bytes

def level(name: String) -> Qr.Level = Qr.Level.parse(name).unwrap!

def encode_bytes(ctx: BDD.Context, args: List[String]) -> BDD.Context
  BDD.set(BDD.set(ctx, BYTES, JSON.from(args[0].to_i!)), LEVEL, JSON.from(args[1]))
end

def encode_text(ctx: BDD.Context, args: List[String]) -> BDD.Context = BDD.set(ctx, TEXT, JSON.from(args[0]))

def encode_at_level(ctx: BDD.Context, args: List[String]) -> BDD.Context
  BDD.set(BDD.set(ctx, TEXT, JSON.from(args[0])), LEVEL, JSON.from(args[1]))
end

def draw(ctx: BDD.Context, args: List[String]) -> BDD.Context = BDD.set(ctx, BORDER, JSON.from(args[0].to_i!))

def text_of(ctx: BDD.Context) -> String = JSON.string(BDD.get(ctx, TEXT).unwrap!).unwrap!

def code_of(ctx: BDD.Context) -> Qr.Code = Qr.encode(text_of(ctx)).unwrap!

def svg_of(ctx: BDD.Context) -> String
  border = JSON.int(BDD.get(ctx, BORDER).unwrap!).unwrap!
  Qr.svg(code_of(ctx), border).unwrap!
end

def check_size(ctx: BDD.Context, args: List[String]) -> BDD.Context
  count = JSON.int(BDD.get(ctx, BYTES).unwrap!).unwrap!
  name = JSON.string(BDD.get(ctx, LEVEL).unwrap!).unwrap!
  code = Qr.encode_bytes(filled(count), level(name)).unwrap!
  found = [code.version, code.size, code.rows.size, code.rows[0].size]
  wanted = [args[0].to_i!, args[1].to_i!, args[1].to_i!, args[1].to_i!]
  BDD.assert(ctx, found == wanted, "version, size and rows: #{found}")
end

def check_level(ctx: BDD.Context, args: List[String]) -> BDD.Context
  name = JSON.string(BDD.get(ctx, LEVEL).unwrap!).unwrap!
  code = Qr.encode(text_of(ctx), level(name)).unwrap!
  BDD.assert(
    ctx,
    code.level == Qr.Level.H and code.version == args[0].to_i!,
    "level #{code.level.name}, version #{code.version}",
  )
end

def check_too_long(ctx: BDD.Context, args: List[String]) -> BDD.Context
  case Qr.encode_bytes(filled(args[0].to_i!), level(args[1]))
    ok(_) -> BDD.assert(ctx, false, "the data was encoded")
    error(e) ->
      BDD.assert(ctx, e.kind == args[2] and e.message.include?("at most #{args[3]}"), "#{e.kind}: #{e.message}")
  end
end

def check_file(ctx: BDD.Context, args: List[String]) -> BDD.Context
  rows = code_of(ctx).rows.map { |row| row.map { |dark| square(dark) }.join("") + "\n" }
  BDD.assert(ctx, rows.join("") == File.read_text(args[0]).unwrap!, "the squares differ from #{args[0]}")
end

def square(dark: Bool) -> String
  if dark
    "#"
  else
    "."
  end
end

def check_utf8(ctx: BDD.Context, args: List[String]) -> BDD.Context
  data = text_of(ctx).bytes
  same = data.size == args[0].to_i! and code_of(ctx) == Qr.encode_bytes(data, Qr.Level.M).unwrap!
  BDD.assert(ctx, same and code_of(ctx).level == Qr.Level.M, "#{data.size} bytes")
end

def check_side(ctx: BDD.Context, args: List[String]) -> BDD.Context
  side = args[0]
  svg = svg_of(ctx)
  framed = svg.include?("viewBox=\"0 0 #{side} #{side}\"")
  field = svg.include?("<rect width=\"#{side}\" height=\"#{side}\" fill=\"#fff\" ")
  BDD.assert(ctx, framed and field, svg.slice(0, 200))
end

# Reads the path back as a reader of SVG would, and compares the units it strokes with the dark squares.
def check_path(ctx: BDD.Context, args: List[String]) -> BDD.Context
  border = args[0].to_i!
  path = svg_of(ctx).split(" d=\"")[1].split("\"")[0]
  commands = Regex.find_all(path, STROKE)
  drawn: List[String] = []
  x = 0
  y = 0
  for command in commands
    across = command.groups[2].text.to_i!
    down = command.groups[3].text.to_i!
    if command.groups[1].text == "M"
      x = across
      y = down
    else
      x += across
      y += down
    end

    for _ in 0...command.groups[4].text.to_i!
      drawn = drawn.push("#{x},#{y}")
      x += 1
    end
  end

  rows = code_of(ctx).rows
  dark = (0...rows.size).flat_map(
    ->(row) {
      (0...rows.size).select { |column| rows[row][column] }.map(->(column) { "#{column + border},#{row + border}" })
    },
  )

  read_whole = commands.map { |command| command.text }.join("") == path
  BDD.assert(ctx, read_whole and drawn == dark, "#{drawn.size} units drawn, #{dark.size} dark squares")
end

def check_self_contained(ctx: BDD.Context, _: List[String]) -> BDD.Context
  svg = svg_of(ctx)
  found = ["<script", "<style", "style=", "href", "url(", "<image", "<use"].select { |part| svg.include?(part) }
  one_path = svg.split("<path ").size == 2
  whole = svg.start_with?("<svg xmlns=\"http://www.w3.org/2000/svg\" ") and svg.end_with?("</svg>")
  BDD.assert(ctx, found.empty? and one_path and whole, "found #{found}")
end

# A presentation attribute on a shape wins over what it would inherit from the page.
def check_shapes(ctx: BDD.Context, _: List[String]) -> BDD.Context
  svg = svg_of(ctx)
  path = svg.split("<path ")[1]
  field = svg.split("<rect ")[1].split("/>")[0]
  wanted = ["stroke-width=\"1\"", "stroke-linecap=\"butt\"", "stroke-dasharray=\"none\""]
  missing = wanted.select { |part| !path.include?(part) }
  BDD.assert(ctx, missing.empty? and field.include?("stroke=\"none\""), "missing #{missing}")
end

def check_untitled(ctx: BDD.Context, _: List[String]) -> BDD.Context
  svg = Qr.svg(code_of(ctx)).unwrap!
  BDD.assert(ctx, svg.include?(" role=\"img\">") and !svg.include?("<title"), svg.slice(0, 200))
end

def check_titled(ctx: BDD.Context, args: List[String]) -> BDD.Context
  svg = Qr.svg(code_of(ctx), 4, args[0]).unwrap!
  BDD.assert(ctx, svg.include?(" role=\"img\"><title>#{args[1]}</title><rect "), svg.slice(0, 200))
end

def check_default_border(ctx: BDD.Context, args: List[String]) -> BDD.Context
  code = code_of(ctx)
  BDD.assert(ctx, Qr.svg(code) == Qr.svg(code, args[0].to_i!), "the default border differs")
end

def check_bad_border(ctx: BDD.Context, args: List[String]) -> BDD.Context
  code = Qr.encode("x").unwrap!
  case Qr.svg(code, args[0].to_i!)
    ok(_) -> BDD.assert(ctx, false, "the border was accepted")
    error(e) -> BDD.assert(ctx, e.kind == "argument", "#{e.kind}: #{e.message}")
  end
end
