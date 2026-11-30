## The steps of the features. A step sets the Markdown and the options, `I render it` runs `Md2html.to_html` in the
## scenario's process and keeps the HTML, and the `Then` steps check it. A long text is built from a table of parts and
## rendered by the program `fixtures/measure.agc`, which answers with the steps it took. In a part, `·` is a space
## and `¶` a line break.

import BDD from "std/bdd"
import Md2html from "../md2html"

def main() -> Void
  BDD.run([
    BDD.step("the Markdown:", &markdown),
    BDD.step("the Markdown is built from:", &built_from),
    BDD.step("the class of {string} is {string}", &class_of),
    BDD.step("the depth limit is {int}", &depth_limit),
    BDD.step("I render it", &render),
    BDD.step("I parse it", &parse),
    BDD.step("I render a heading of level {int} with the text {string}", &render_heading),
    BDD.step("I render a tree of {int} block quotes, each in the one before, around a paragraph", &render_deep_tree),
    BDD.step("I render the spec examples of {string}", &render_examples),
    BDD.step("the program renders it and counts {string}", &program_renders),
    BDD.step("the program renders it, and again with each count three times larger", &program_renders_scaled),
    BDD.step("the HTML is:", &html_is),
    BDD.step("the HTML has {int} of {string}", &html_has),
    BDD.step("the tree is:", &tree_is),
    BDD.step("every example that is not skipped gives the HTML of the spec", &examples_pass),
    BDD.step("{int} examples were checked", &examples_checked),
    BDD.step("it counted {int}", &counted),
    BDD.step("it took fewer than {int} steps for each character", &steps_per_char),
    BDD.step("the larger text took less than 3.5 times the steps", &scaled_steps),
  ])
end

private

SPEC = "specs/fixtures/commonmark.json"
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
  max_depth: Int = 32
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
end

struct Reply
  chars: Int
  lines: Int
  steps: Int
  scaled_steps: Int
  tags: Int
end

def markdown(ctx: BDD.Context, _args: List[String]) -> BDD.Context = BDD.set(ctx, TEXT, JSON.from(BDD.doc_string(ctx)))

# The table has a header row, then one row for each part: its text and how many times it repeats.
def built_from(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  rows = BDD.table(ctx).drop(1)
  parts = rows.map do |row|
    Part(text: row[0].replace(SPACE_MARK, " ").replace(LINE_MARK, "\n"), count: row[1].to_i!)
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

def options(ctx: BDD.Context) -> Md2html.Options
  s = settings(ctx)
  Md2html.Options(classes: s.classes, max_depth: s.max_depth)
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

def render_examples(ctx: BDD.Context, args: List[String]) -> BDD.Context
  spec = JSON.decode(File.read_text(SPEC).unwrap!, Spec).unwrap!
  skipped = spec.skipped.map do |s| s.example end
  failures: List[String] = []
  checked = 0
  for e in spec.examples
    if e.section == args[0] and !skipped.include?(e.example)
      checked += 1
      got = Md2html.to_html(e.markdown)
      if got != e.html
        failures = failures.push(
          "example #{e.example}: #{e.markdown.inspect} gave #{got.inspect}, not #{e.html.inspect}",
        )
      end
    end
  end

  BDD.set(BDD.set(ctx, FAILURES, JSON.from(failures)), CHECKED, JSON.from(checked))
end

def program_renders(ctx: BDD.Context, args: List[String]) -> BDD.Context = ask_program(ctx, args[0], 1)

def program_renders_scaled(ctx: BDD.Context, _args: List[String]) -> BDD.Context = ask_program(ctx, "<p>", 3)

def ask_program(ctx: BDD.Context, tag: String, scale: Int) -> BDD.Context
  parts = JSON.decode(BDD.get(ctx, PARTS).unwrap!, List[Part]).unwrap!
  request = Request(parts: parts, max_depth: settings(ctx).max_depth, tag: tag, scale: scale)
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
