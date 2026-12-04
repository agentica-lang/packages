## Writes md2html-0.3.0.json, the HTML of each spec example in md2html 0.3.0. It is run once, from a checkout of the tag
## md2html-0.3.0 with this file copied into its specs/fixtures/: `agentica specs/fixtures/before.agc` in md2html/,
## then the JSON lines it prints become the "examples" of the golden.

import Md2html from "../../src/md2html"

struct Example
  example: Int
  section: String
  markdown: String
  html: String
end

struct Spec
  examples: List[Example]
end

struct Before
  example: Int
  html: String
  spec_html: String
end

def main() -> Void
  spec = JSON.decode(File.read_text("specs/fixtures/commonmark.json").unwrap!, Spec).unwrap!
  spec_options = Md2html.Options(rel: "", images: true)
  for e in spec.examples
    before = Before(
      example: e.example,
      html: Md2html.to_html(e.markdown),
      spec_html: Md2html.to_html(e.markdown, spec_options),
    )

    puts(JSON.encode(before))
  end
end
