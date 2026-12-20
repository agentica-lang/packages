## Lists and reads the Agent Skills (`skills/<name>/SKILL.md` and Markdown references) of a project's dependencies.
##
## ```sh
## agentica deps/skills/cli.agc                        # list dependencies, versions and skills
## agentica deps/skills/cli.agc db                     # read the skill of db (or list its skills / modules)
## agentica deps/skills/cli.agc db references/orm.md   # read one Markdown reference
## agentica deps/skills/cli.agc --json                 # JSON output on any command
## ```
##
## Exit 0 on success, 1 on a failure, 2 on bad usage.

import Skills from "src/skills"
import OP from "std/option_parser"
import {Kind, Opt} from "std/option_parser"

private

PROGRAM = "skills"

struct Options
  json: Bool
  words: List[String]
end

def main() -> Void
  options = System.args()
    |> parse_options()
    |> OP.run!()

  cwd = Path.cwd()
  if !cwd.ok?
    IO.warn("#{PROGRAM}: #{Skills.printable(cwd.message)}")
    System.exit(1)
  end

  case Skills.query(cwd.unwrap!, options.words)
    ok(packages) ->
      if options.json
        print(Skills.format_json(packages))
      else
        print(Skills.format_text(packages))
      end

      if Skills.has_errors?(packages)
        System.exit(1)
      end

    error(e) ->
      IO.warn("#{PROGRAM}: #{Skills.printable(e.message)}")
      if e.is_a?("skills.usage")
        System.exit(2)
      end

      System.exit(1)
  end
end

def parse_options(args: List[String]) -> Result[Options]
  parser = OP.new(
    PROGRAM,
    "Lists and reads the Agent Skills of a project's direct dependencies (NAME[/SKILL] [FILE]).",
    [],
    [Opt(name: "json", kind: Kind.Flag, help: "print JSON")],
    "TARGET",
  )

  parsed = try OP.parse(parser, args)
  words = OP.rest(parsed)
  if words.size > 2 or words.include?("")
    return error("#{PROGRAM}: usage: #{PROGRAM} [NAME[/SKILL] [FILE]] [--json]\nTry '#{PROGRAM} --help'")
  end

  ok(Options(json: OP.flag(parsed, "json"), words: words))
end
