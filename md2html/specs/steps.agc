## The steps of the features. A step sets the Markdown and the options, `I render it` runs `Md2html.to_html` in the
## scenario's process and keeps the HTML, and the `Then` steps check it. A long text is built from a table of parts and
## rendered by the program `fixtures/measure.agc`, which answers with the steps it took. In a part, `·` is a space
## and `¶` a line break.

import BDD from "std/bdd"
import Md2html from "../src/md2html"

def main() -> Void
  BDD.run([
    BDD.step("the Markdown:", &markdown),
    BDD.step("the Markdown is built from:", &built_from),
    BDD.step("the Markdown is {string}", &markdown_line),
    BDD.step("the class of {string} is {string}", &class_of),
    BDD.step("the depth limit is {int}", &depth_limit),
    BDD.step("the rel is {string}", &rel_is),
    BDD.step("images are on", &images_on),
    BDD.step("bare autolinks are off", &autolinks_off),
    BDD.step("I render a tree of {int} emphases, each in the one before, around a text", &render_deep_inlines),
    BDD.step("I render the spec examples skipped for a link to another destination", &render_link_examples),
    BDD.step("I render it", &render),
    BDD.step("I parse it", &parse),
    BDD.step("I render a heading of level {int} with the text {string}", &render_heading),
    BDD.step("I render a tree of {int} block quotes, each in the one before, around a paragraph", &render_deep_tree),
    BDD.step("I render the spec examples of {string}", &render_examples),
    BDD.step("I render the spec examples {int} to {int} with bare autolinks off", &render_as_before),
    BDD.step("I render the spec examples {int} to {int} with bare autolinks on", &render_as_before_with_links),
    BDD.step("tables are off", &tables_off),
    BDD.step("I render a table built by hand with a short row and a long row", &render_table_tree),
    BDD.step("I render that table nested in {int} block quotes", &render_nested_table),
    BDD.step("the program renders it and counts {string}", &program_renders),
    BDD.step("the program renders it, and again with each count three times larger", &program_renders_scaled),
    BDD.step("the HTML is:", &html_is),
    BDD.step("the HTML is {string}", &html_line_is),
    BDD.step("the HTML has {int} of {string}", &html_has),
    BDD.step("the tree is:", &tree_is),
    BDD.step("every example that is not skipped gives the HTML of the spec", &examples_pass),
    BDD.step("every text gives the same HTML", &examples_pass),
    BDD.step("{int} examples were checked", &examples_checked),
    BDD.step("it counted {int}", &counted),
    BDD.step("it took fewer than {int} steps for each character", &steps_per_char),
    BDD.step("the larger text took less than 3.5 times the steps", &scaled_steps),
  ])
end

private

SPEC = "specs/fixtures/commonmark.json"
BEFORE = "specs/fixtures/md2html-0.3.0.json"
MEASURE = "fixtures/measure.agc"
REPLY_MS = 25_000
TEXT = "text"
PARTS = "parts"
OPTIONS = "options"
HTML = "html"
TREE = "tree"
REPLY = "reply"
FAILURES = "failures"
CHECKED = "checked"
SPACE_MARK = "·"
LINK_OPEN = "<a href=\""
# The spec's HTML has no rel and writes images.
SPEC_OPTIONS = Md2html.Options(rel: "", images: true, autolinks: false)
BARE_EXAMPLES = {
  608: "<p>&lt; <a href=\"https://foo.bar\" rel=\"nofollow\">https://foo.bar</a> &gt;</p>\n",
  611: "<p><a href=\"https://example.com\" rel=\"nofollow\">https://example.com</a></p>\n",
  606: "<p>&lt;<a href=\"mailto:foo+@bar.example.com\" rel=\"nofollow\">foo+@bar.example.com</a>&gt;</p>\n",
  612: "<p><a href=\"mailto:foo@bar.example.com\" rel=\"nofollow\">foo@bar.example.com</a></p>\n",
}
LINE_MARK = "¶"

struct Example
  example: Int
  section: String
  markdown: String
  html: String
end

struct Skip
  example: Int
  reason: String
end

struct Spec
  spec: String
  examples: List[Example]
  skipped: List[Skip]
end

struct Settings
  classes: Map[String, String] = {}
  rel: String = "nofollow"
  images: Bool = false
  tables: Bool = true
  max_depth: Int = 32
  autolinks: Bool = true
end

# The HTML of each spec example in md2html 0.3.0, with the default options and with the spec's.
struct Before
  example: Int
  html: String
  spec_html: String
end

struct BeforeFile
  examples: List[Before]
end

# The request and the reply of fixtures/measure.agc.
struct Part
  text: String
  count: Int
end

struct Request
  parts: List[Part]
  max_depth: Int
  tag: String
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

def markdown(ctx: BDD.Context, _args: List[String]) -> BDD.Context = BDD.set(ctx, TEXT, JSON.from(BDD.doc_string(ctx)))

def markdown_line(ctx: BDD.Context, args: List[String]) -> BDD.Context = BDD.set(ctx, TEXT, JSON.from(args[0]))

# The table has a header row, then one row for each part: its text and how many times it repeats. A third column,
# `rise`, when there, makes the part runs of the text of each length from 1 to `rise`, each run ending with a space.
def built_from(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  rows = BDD.table(ctx).drop(1)
  parts = rows.map do |row|
    text = row[0].replace(SPACE_MARK, " ").replace(LINE_MARK, "\n")
    if row.size > 2 and row[2].to_i! > 0
      text = (1..row[2].to_i!).map { |i| text * i + " " }.join("")
    end

    Part(text: text, count: row[1].to_i!)
  end

  BDD.set(ctx, PARTS, JSON.from(parts))
end

def settings(ctx: BDD.Context) -> Settings
  case BDD.get(ctx, OPTIONS)
    ok(value) -> JSON.decode(value, Settings).unwrap!
    error(_) -> Settings()
  end
end

def class_of(ctx: BDD.Context, args: List[String]) -> BDD.Context
  s = settings(ctx)
  BDD.set(ctx, OPTIONS, JSON.from(s.with(classes: s.classes.put(args[0], args[1]))))
end

def depth_limit(ctx: BDD.Context, args: List[String]) -> BDD.Context
  BDD.set(ctx, OPTIONS, JSON.from(settings(ctx).with(max_depth: args[0].to_i!)))
end

def rel_is(ctx: BDD.Context, args: List[String]) -> BDD.Context
  BDD.set(ctx, OPTIONS, JSON.from(settings(ctx).with(rel: args[0])))
end

def images_on(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  BDD.set(ctx, OPTIONS, JSON.from(settings(ctx).with(images: true)))
end

def tables_off(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  BDD.set(ctx, OPTIONS, JSON.from(settings(ctx).with(tables: false)))
end

def autolinks_off(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  BDD.set(ctx, OPTIONS, JSON.from(settings(ctx).with(autolinks: false)))
end

def options(ctx: BDD.Context) -> Md2html.Options
  s = settings(ctx)
  Md2html.Options(
    classes: s.classes,
    rel: s.rel,
    images: s.images,
    tables: s.tables,
    max_depth: s.max_depth,
    autolinks: s.autolinks,
  )
end

def text(ctx: BDD.Context) -> String = JSON.string(BDD.get(ctx, TEXT).unwrap!).unwrap!

def render(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  BDD.set(ctx, HTML, JSON.from(Md2html.to_html(text(ctx), options(ctx))))
end

def parse(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  BDD.set(ctx, TREE, JSON.from(Md2html.parse(text(ctx), options(ctx)).inspect))
end

def render_heading(ctx: BDD.Context, args: List[String]) -> BDD.Context
  heading = Md2html.Block.Heading(args[0].to_i!, [Md2html.Inline.Text(args[1])])
  BDD.set(ctx, HTML, JSON.from(Md2html.render([heading])))
end

def render_deep_tree(ctx: BDD.Context, args: List[String]) -> BDD.Context
  tree = Md2html.Block.Paragraph([Md2html.Inline.Text("deep")])
  for _ in 0...args[0].to_i!
    tree = Md2html.Block.Quote([tree])
  end

  BDD.set(ctx, HTML, JSON.from(Md2html.render([tree], options(ctx))))
end

def cell(text: String) -> List[Md2html.Inline] = [Md2html.Inline.Text(text)]

# Two columns; the first row has one cell and the second three.
def table_tree() -> Md2html.Block
  aligns = [Md2html.Align.Left, Md2html.Align.Default]
  Md2html.Block.Table(aligns, [cell("a"), cell("b")], [[cell("c")], [cell("d"), cell("e"), cell("f")]])
end

def render_table_tree(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  BDD.set(ctx, HTML, JSON.from(Md2html.render([table_tree()], options(ctx))))
end

def render_nested_table(ctx: BDD.Context, args: List[String]) -> BDD.Context
  tree = table_tree()
  for _ in 0...args[0].to_i!
    tree = Md2html.Block.Quote([tree])
  end

  BDD.set(ctx, HTML, JSON.from(Md2html.render([tree], options(ctx))))
end

def render_deep_inlines(ctx: BDD.Context, args: List[String]) -> BDD.Context
  tree = Md2html.Inline.Text("deep")
  for _ in 0...args[0].to_i!
    tree = Md2html.Inline.Emphasis([tree])
  end

  BDD.set(ctx, HTML, JSON.from(Md2html.render([Md2html.Block.Paragraph([tree])], options(ctx))))
end

# The spec's HTML assumes raw HTML and any link destination; md2html writes a link to anything but http, https and
# mailto as its text, so these examples are checked against the spec's HTML with those links taken out. The ones
# with an image are left out: an image to such a source is its description, which may hold markup that `alt` drops.
def render_link_examples(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  spec = JSON.decode(File.read_text(SPEC).unwrap!, Spec).unwrap!
  chosen = spec.skipped.select do |s| s.reason.start_with?("a link to") and !s.reason.include?(";") end
  numbers = chosen.map do |s| s.example end
  failures: List[String] = []
  checked = 0
  for e in spec.examples
    if numbers.include?(e.example) and !e.html.include?("<img")
      checked += 1
      got = Md2html.to_html(e.markdown, SPEC_OPTIONS)
      want = links_as_text(e.html)
      if got != want
        failures = failures.push(
          "example #{e.example}: #{e.markdown.inspect} gave #{got.inspect}, not #{want.inspect}",
        )
      end
    end
  end

  BDD.set(BDD.set(ctx, FAILURES, JSON.from(failures)), CHECKED, JSON.from(checked))
end

# The HTML with each `<a href="X">...</a>` whose X is not http, https or mailto replaced by what it holds. The spec's
# links never nest, so the first `</a>` after an opening tag closes it.
def links_as_text(html: String) -> String
  pieces = html.split(LINK_OPEN)
  out = pieces[0]
  for piece in pieces.drop(1)
    href = piece.split("\"")[0].downcase
    if href.start_with?("http:") or href.start_with?("https:") or href.start_with?("mailto:")
      out = out + LINK_OPEN + piece
    else
      tag_end = piece.index_of(">").unwrap_or(0) + 1
      after_tag = piece.slice(tag_end, piece.length - tag_end)
      close = after_tag.index_of("</a>").unwrap_or(after_tag.length - 4)
      out = out + after_tag.slice(0, close) + after_tag.slice(close + 4, after_tag.length - close - 4)
    end
  end

  out
end

def render_examples(ctx: BDD.Context, args: List[String]) -> BDD.Context
  spec = JSON.decode(File.read_text(SPEC).unwrap!, Spec).unwrap!
  skipped = spec.skipped.map do |s| s.example end
  failures: List[String] = []
  checked = 0
  for e in spec.examples
    if e.section == args[0] and !skipped.include?(e.example)
      checked += 1
      got = Md2html.to_html(e.markdown, SPEC_OPTIONS)
      if got != e.html
        failures = failures.push(
          "example #{e.example}: #{e.markdown.inspect} gave #{got.inspect}, not #{e.html.inspect}",
        )
      end
    end
  end

  BDD.set(BDD.set(ctx, FAILURES, JSON.from(failures)), CHECKED, JSON.from(checked))
end

# md2html 0.3.0 read no bare autolinks, so with them off each example gives the HTML it gave then, with the default
# options and with the spec's.
def render_as_before(ctx: BDD.Context, args: List[String]) -> BDD.Context = compare_before(ctx, args, &same_off)

# With bare autolinks on, only the examples of BARE_EXAMPLES change.
def render_as_before_with_links(ctx: BDD.Context, args: List[String]) -> BDD.Context
  compare_before(ctx, args, &same_on)
end

def same_off(e: Example, want: Before) -> Bool
  off = Md2html.to_html(e.markdown, Md2html.Options(autolinks: false))
  off == want.html and Md2html.to_html(e.markdown, SPEC_OPTIONS) == want.spec_html
end

def same_on(e: Example, want: Before) -> Bool = Md2html.to_html(e.markdown) == BARE_EXAMPLES.get(e.example, want.html)

# The examples numbered `args[0]` to `args[1]`, each with what md2html 0.3.0 wrote for it, kept as a failure when
# `same` does not hold.
def compare_before(ctx: BDD.Context, args: List[String], same: Fn[Example, Before, Bool]) -> BDD.Context
  spec = JSON.decode(File.read_text(SPEC).unwrap!, Spec).unwrap!
  before = JSON.decode(File.read_text(BEFORE).unwrap!, BeforeFile).unwrap!
  first = args[0].to_i!
  last = args[1].to_i!
  failures: List[String] = []
  checked = 0
  for i in 0...spec.examples.size
    e = spec.examples[i]
    next if e.example < first or e.example > last

    want = before.examples[i]
    checked += 1
    if want.example != e.example or !same.call(e, want)
      failures = failures.push("example #{e.example}: #{e.markdown.inspect}")
    end
  end

  BDD.set(BDD.set(ctx, FAILURES, JSON.from(failures)), CHECKED, JSON.from(checked))
end

def program_renders(ctx: BDD.Context, args: List[String]) -> BDD.Context = ask_program(ctx, args[0], 1)

def program_renders_scaled(ctx: BDD.Context, _args: List[String]) -> BDD.Context = ask_program(ctx, "<p>", 3)

def ask_program(ctx: BDD.Context, tag: String, scale: Int) -> BDD.Context
  parts = JSON.decode(BDD.get(ctx, PARTS).unwrap!, List[Part]).unwrap!
  s = settings(ctx)
  request = Request(parts: parts, max_depth: s.max_depth, tag: tag, scale: scale, autolinks: s.autolinks)
  running = BDD.given_program(ctx, MEASURE)
  asked = BDD.when_line(running, JSON.encode(request))
  case BDD.read_line(asked, REPLY_MS)
    ok(line) -> BDD.set(asked, REPLY, JSON.parse(line).unwrap!)
    error(e) -> BDD.assert(asked, false, "no reply from the program: #{e.message}")
  end
end

def reply(ctx: BDD.Context) -> Reply = JSON.decode(BDD.get(ctx, REPLY).unwrap!, Reply).unwrap!

def html(ctx: BDD.Context) -> String = JSON.string(BDD.get(ctx, HTML).unwrap!).unwrap!

def html_is(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  expected = BDD.doc_string(ctx)
  got = html(ctx)
  BDD.assert(ctx, got == expected, "the HTML is #{got.inspect}, not #{expected.inspect}")
end

def html_line_is(ctx: BDD.Context, args: List[String]) -> BDD.Context
  expected = args[0] + "\n"
  got = html(ctx)
  BDD.assert(ctx, got == expected, "the HTML is #{got.inspect}, not #{expected.inspect}")
end

def html_has(ctx: BDD.Context, args: List[String]) -> BDD.Context
  count = html(ctx).split(args[1]).size - 1
  BDD.assert(ctx, count == args[0].to_i!, "the HTML has #{count} of #{args[1]}, not #{args[0]}")
end

def tree_is(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  got = JSON.string(BDD.get(ctx, TREE).unwrap!).unwrap!
  expected = BDD.doc_string(ctx)
  BDD.assert(ctx, got == expected, "the tree is #{got}")
end

def examples_pass(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  failures = JSON.decode(BDD.get(ctx, FAILURES).unwrap!, List[String]).unwrap!
  BDD.assert(ctx, failures.empty?, failures.join("\n"))
end

def examples_checked(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = JSON.int(BDD.get(ctx, CHECKED).unwrap!).unwrap!
  BDD.assert(ctx, checked == args[0].to_i!, "#{checked} examples were checked, not #{args[0]}")
end

def counted(ctx: BDD.Context, args: List[String]) -> BDD.Context
  tags = reply(ctx).tags
  BDD.assert(ctx, tags == args[0].to_i!, "it counted #{tags}, not #{args[0]}")
end

def steps_per_char(ctx: BDD.Context, args: List[String]) -> BDD.Context
  r = reply(ctx)
  BDD.assert(ctx, r.steps < args[0].to_i! * r.chars, "#{r.steps} steps for #{r.chars} characters")
end

def scaled_steps(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  r = reply(ctx)
  # 3.5 times, in whole numbers.
  BDD.assert(ctx, r.scaled_steps * 2 < r.steps * 7, "#{r.scaled_steps} steps, against #{r.steps} for a third")
end
