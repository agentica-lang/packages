## The program under test of the work scenarios. A scenario's step has a budget of a million steps, too few for the
## long texts, so this program renders them: it reads one JSON line (a `Request`), builds the text, renders it and
## writes one JSON line (a `Reply`) with the steps it took.

import Md2html from "../../src/md2html"

struct Part
  text: String
  count: Int
end

struct Request
  parts: List[Part]
  max_depth: Int
  # The tag to count in the HTML.
  tag: String
  # When above 1, the text is also built with every count that many times larger and rendered again.
  scale: Int
  autolinks: Bool
end

struct Reply
  chars: Int
  lines: Int
  steps: Int
  scaled_steps: Int
  tags: Int
end

struct Measured
  steps: Int
  html: String
end

def main() -> Void
  request = JSON.decode(IO.gets!, Request).unwrap!
  text = build(request.parts, 1)
  options = Md2html.Options(max_depth: request.max_depth, autolinks: request.autolinks)
  first = measure(text, options)
  scaled_steps = 0
  if request.scale > 1
    scaled_steps = measure(build(request.parts, request.scale), options).steps
  end

  reply = Reply(
    chars: text.length,
    lines: text.split("\n").size,
    steps: first.steps,
    scaled_steps: scaled_steps,
    tags: first.html.split(request.tag).size - 1,
  )

  puts(JSON.encode(reply))
end

private

def build(parts: List[Part], scale: Int) -> String = parts.map { |p| p.text * (p.count * scale) }.join("")

def measure(text: String, options: Md2html.Options) -> Measured
  before = System.Profile.steps()
  html = Md2html.to_html(text, options)
  Measured(steps: System.Profile.steps() - before, html: html)
end
