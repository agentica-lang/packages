## The steps of the features. A step sets the Markdown and the options, `I render it` runs `Md2html.to_html` in the
## scenario's process and keeps the HTML and the steps it took, and the `Then` steps check them.

import BDD from "std/bdd"
import Md2html from "../md2html"

def main() -> Void
  BDD.run([
    BDD.step("the Markdown:", &markdown),
    BDD.step("the Markdown is {int} copies of {string}", &copies),
    BDD.step("the Markdown is {int} copies of {string} and a space", &spaced_copies),
    BDD.step("the Markdown is {int} lines of {string}", &lines),
    BDD.step("the class of {string} is {string}", &class_of),
    BDD.step("the depth limit is {int}", &depth_limit),
    BDD.step("I render it", &render),
    BDD.step("I parse it", &parse),
    BDD.step("I render a heading of level {int} with the text {string}", &render_heading),
    BDD.step("I render the spec examples of {string}", &render_examples),
    BDD.step("the HTML is:", &html_is),
    BDD.step("the HTML has {int} of {string}", &html_has),
    BDD.step("the tree is:", &tree_is),
    BDD.step("the render took fewer than {int} steps for each character", &steps_per_char),
    BDD.step("the render took fewer than {int} steps for each line", &steps_per_line),
    BDD.step("every example that is not skipped gives the HTML of the spec", &examples_pass),
    BDD.step("{int} examples were checked", &examples_checked),
  ])
end

private

SPEC = "specs/fixtures/commonmark.json"
TEXT = "text"
OPTIONS = "options"
HTML = "html"
TREE = "tree"
STEPS = "steps"
FAILURES = "failures"
CHECKED = "checked"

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

def markdown(ctx: BDD.Context, _args: List[String]) -> BDD.Context = BDD.set(ctx, TEXT, JSON.from(BDD.doc_string(ctx)))

def copies(ctx: BDD.Context, args: List[String]) -> BDD.Context
  BDD.set(ctx, TEXT, JSON.from(args[1] * args[0].to_i!))
end

def spaced_copies(ctx: BDD.Context, args: List[String]) -> BDD.Context
  BDD.set(ctx, TEXT, JSON.from((args[1] + " ") * args[0].to_i!))
end

def lines(ctx: BDD.Context, args: List[String]) -> BDD.Context
  BDD.set(ctx, TEXT, JSON.from((args[1] + "\n") * args[0].to_i!))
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
  source = text(ctx)
  opts = options(ctx)
  before = System.Profile.steps()
  html = Md2html.to_html(source, opts)
  used = System.Profile.steps() - before
  BDD.set(BDD.set(ctx, HTML, JSON.from(html)), STEPS, JSON.from(used))
end

def parse(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  BDD.set(ctx, TREE, JSON.from(Md2html.parse(text(ctx), options(ctx)).inspect))
end

def render_heading(ctx: BDD.Context, args: List[String]) -> BDD.Context
  heading = Md2html.Block.Heading(args[0].to_i!, [Md2html.Inline.Text(args[1])])
  BDD.set(ctx, HTML, JSON.from(Md2html.render([heading])))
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

def steps_per_char(ctx: BDD.Context, args: List[String]) -> BDD.Context
  used = JSON.int(BDD.get(ctx, STEPS).unwrap!).unwrap!
  size = [text(ctx).length, 1].max.unwrap!
  BDD.assert(ctx, used < args[0].to_i! * size, "#{used} steps for #{size} characters")
end

def examples_pass(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  failures = JSON.decode(BDD.get(ctx, FAILURES).unwrap!, List[String]).unwrap!
  BDD.assert(ctx, failures.empty?, failures.join("\n"))
end

def examples_checked(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = JSON.int(BDD.get(ctx, CHECKED).unwrap!).unwrap!
  BDD.assert(ctx, checked == args[0].to_i!, "#{checked} examples were checked, not #{args[0]}")
end

def steps_per_line(ctx: BDD.Context, args: List[String]) -> BDD.Context
  used = JSON.int(BDD.get(ctx, STEPS).unwrap!).unwrap!
  count = [text(ctx).split("\n").size - 1, 1].max.unwrap!
  BDD.assert(ctx, used < args[0].to_i! * count, "#{used} steps for #{count} lines")
end
