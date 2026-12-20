## Lists and reads the Agent Skills (`skills/<name>/SKILL.md` and Markdown references) of a project's direct
## dependencies and workspace dependency members, falling back to `agentica doc` commands when a package has no skill.

import Fetch from "fetch"
import Project from "project"

## One discovered skill summary.
struct Skill
  selector: String
  description: String
end

## The query result for one dependency. `problem` is empty on success and serialized as `"error"` in JSON.
struct Package
  name: String
  version: String
  skills: List[Skill]
  modules: List[String]
  selector: String
  file: String
  text: String
  problem: String
end

## Runs a skills query from working folder `dir` with 0..2 positional `words`.
## Returns errors with kind `"skills.usage"` (exit 2) or `"skills.failed"` (exit 1).
def query(dir: String, words: List[String]) -> Result[List[Package]]
  project = Project.load(dir)
  return error(project.message, kind: "skills.failed") if !project.ok?

  loaded = project.unwrap!
  target = ""
  if !words.empty?
    target = words[0]
  end

  selected: List[Project.Entry] = []
  for entry in loaded.entries
    if target.empty? or target == entry.name or target.start_with?("#{entry.name}/")
      selected = selected.push(entry)
    end
  end

  return error("unknown dependency: #{target}", kind: "skills.usage") if !target.empty? and selected.empty?

  packages: List[Package] = []
  for entry in selected
    version = Project.version_label(entry)
    blank = Package(
      name: entry.name,
      version: version,
      skills: [],
      modules: [],
      selector: "",
      file: "",
      text: "",
      problem: "",
    )

    case inspect_entry(loaded, dir, entry, blank, words)
      ok(pkg) -> packages = packages.push(pkg)
      error(e) ->
        if words.empty?
          # Listing all dependencies must not let one failing dependency hide the rest.
          packages = packages.push(blank.with(problem: e.message))
        else
          return error(e.message, kind: e.kind)
        end
    end
  end

  ok(packages)
end

## Whether any package in the result recorded a per-dependency error.
def has_errors?(packages: List[Package]) -> Bool = packages.any? { |pkg| !pkg.problem.empty? }

## Formats the query result as plain text, with CRLF normalized and control characters escaped.
def format_text(packages: List[Package]) -> String
  lines: List[String] = []
  for pkg in packages
    label = "#{pkg.name}@#{pkg.version}"
    if !pkg.problem.empty?
      lines = lines.push("#{label}  (error: #{one_line(pkg.problem)})")
    elsif !pkg.file.empty?
      text = pkg.text.replace("\r\n", "\n")
      return printable("#{label}\n#{text}")
    elsif pkg.skills.empty?
      lines = lines.push("#{label}  (no skill)")
      for path in pkg.modules
        lines = lines.push("  agentica doc #{path}")
      end
    else
      for skill in pkg.skills
        line = "#{label}  #{skill.selector}  #{skill.description}".strip
        lines = lines.push(line)
      end
    end
  end

  return "" if lines.empty?

  "#{printable(lines.join("\n"))}\n"
end

## Formats the query result as one JSON line with control characters escaped.
def format_json(packages: List[Package]) -> String
  items = packages.map do |pkg|
    JSON.object({
      "name": JSON.from(pkg.name),
      "version": JSON.from(pkg.version),
      "skills": JSON.from(pkg.skills),
      "modules": JSON.from(pkg.modules),
      "selector": JSON.from(pkg.selector),
      "file": JSON.from(pkg.file),
      "text": JSON.from(pkg.text),
      "error": JSON.from(pkg.problem),
    })
  end

  envelope = JSON.object({"version": JSON.from(1), "command": JSON.from("skills"), "packages": JSON.array(items)})

  "#{printable(JSON.encode(envelope))}\n"
end

## Extracts the `description:` field from YAML front matter (plain, multiline, folded, literal, or quoted).
def description(text: String) -> String
  lines = text.replace("\r\n", "\n").split("\n")
  return "" if lines[0].strip != "---"

  for index in 1...lines.size
    line = lines[index]
    break if line.strip == "---"
    next if !line.start_with?("description:")

    first = line.slice(12, line.length - 12).strip
    parts: List[String] = []
    if !BLOCK_SCALARS.include?(first)
      parts = parts.push(first)
    end

    for continuation in lines.drop(index + 1)
      next if continuation.strip.empty?
      break if !continuation.start_with?(" ") and !continuation.start_with?("\t")

      parts = parts.push(continuation.strip)
    end

    value = parts.join(" ")
    for quote in ["'", "\""]
      if value.length >= 2 and value.start_with?(quote) and value.end_with?(quote)
        return value.slice(1, value.length - 2)
      end
    end

    return value
  end

  ""
end

## Whether `file` is a safe relative path inside a skill folder (no empty/hidden/`..` parts, `\`, `:`, or controls).
def safe_file?(file: String) -> Bool
  return false if file.empty?

  for ch in file.split("")
    code = ch.code
    return false if code < 32 or (code >= 127 and code <= 159)
  end

  for part in file.split("/")
    return false if part.empty? or part.start_with?(".") or part.include?("\\") or part.include?(":")
  end

  true
end

## Escapes ASCII and C1 control characters (other than LF and TAB) as `\uXXXX`.
def printable(text: String) -> String
  parts: List[String] = []
  for ch in text.split("")
    code = ch.code
    if (code < 32 and code != 10 and code != 9) or (code >= 127 and code <= 159)
      parts = parts.push("\\u#{hex4(code)}")
    else
      parts = parts.push(ch)
    end
  end

  parts.join("")
end

private

BLOCK_SCALARS = Set.new(["", ">", ">-", ">+", "|", "|-", "|+"])
HEX_DIGITS = "0123456789ABCDEF".split("")
SKIPPED_TOP = Set.new(["_build", "agc_libs", "deps"])

def inspect_entry(
  project: Project.Project,
  cwd: String,
  entry: Project.Entry,
  blank: Package,
  words: List[String],
) -> Result[Package]
  folder = try resolve_skills_folder(project, entry)
  files = try list_skill_files(folder)
  dirs: List[String] = []
  for path in files
    parts = path.split("/")
    if parts.size == 3 and parts[0] == "skills" and parts[2] == "SKILL.md" and safe_file?(parts[1])
      dirs = dirs.push(parts[1])
    end
  end

  if words.empty? or (words[0] == entry.name and dirs.size > 1)
    summaries: List[Skill] = []
    for dir in dirs.sort
      selector = entry.name
      if dirs.size > 1
        selector = "#{entry.name}/#{dir}"
      end

      text = read_skill_file(folder, dir, "SKILL.md").unwrap_or("")
      summaries = summaries.push(Skill(selector: selector, description: description(text)))
    end

    if words.size == 2
      choices = summaries.map { |skill| skill.selector }
      return error("choose a skill from #{choices.join(", ")}", kind: "skills.usage")
    end

    return ok(blank.with(skills: summaries))
  end

  if dirs.empty? and words.size == 1 and words[0] == entry.name
    modules = try list_fallback_modules(project, cwd, entry)
    return ok(blank.with(modules: modules))
  end

  chosen = ""
  if words[0] == entry.name and dirs.size == 1
    chosen = dirs[0]
  elsif words[0].start_with?("#{entry.name}/")
    candidate = words[0].slice(entry.name.length + 1, words[0].length - entry.name.length - 1)
    if dirs.include?(candidate)
      chosen = candidate
    else
      return error("unknown skill: #{words[0]}", kind: "skills.usage")
    end
  else
    return error("unknown skill: #{words[0]}", kind: "skills.usage")
  end

  file = "SKILL.md"
  if words.size == 2
    file = words[1]
  end

  if !safe_file?(file) or !markdown?(file) or !files.include?("skills/#{chosen}/#{file}")
    return error("expected a Markdown file inside the skill folder", kind: "skills.usage")
  end

  text = try read_skill_file(folder, chosen, file)
  ok(blank.with(selector: "#{entry.name}/#{chosen}", file: file, text: text))
end

def resolve_skills_folder(project: Project.Project, entry: Project.Entry) -> Result[String]
  if Project.in_place?(entry)
    folder = Project.in_place_folder(project, entry)
    return error(folder.message, kind: "skills.failed") if !folder.ok?

    real = Path.real(folder.unwrap!)
    return error("cannot read folder of #{entry.name}: #{folder.unwrap!}", kind: "skills.failed") if !real.ok?

    info = File.stat(real.unwrap!)
    if !info.ok? or info.unwrap!.kind != "directory"
      return error("folder of #{entry.name} is not a directory: #{folder.unwrap!}", kind: "skills.failed")
    end

    return ok(real.unwrap!)
  end

  fetched = Fetch.ensure(entry)
  return error(fetched.message, kind: "skills.failed") if !fetched.ok?

  ok(fetched.unwrap!)
end

# Walks only an exact lower-case `skills/` directory under `root`, refusing symbolic links and non-regular files.
def list_skill_files(root: String) -> Result[List[String]]
  top = Dir.list(root)
  return error("cannot list #{root}: #{top.message}", kind: "skills.failed") if !top.ok?

  # Exact case match prevents `SKILLS/` from matching `skills/` on case-insensitive file systems.
  return ok([]) if !top.unwrap!.include?("skills")

  skills_dir = Project.join_path(root, "skills")
  info = File.lstat(skills_dir)
  return error("cannot stat #{skills_dir}: #{info.message}", kind: "skills.failed") if !info.ok?

  kind = info.unwrap!.kind
  return error("symbolic link in skills/: #{skills_dir}", kind: "skills.failed") if kind == "link"
  return ok([]) if kind != "directory"

  found: List[String] = []
  pending = ["skills"]
  while !pending.empty?
    rel = pending[pending.size - 1]
    pending = pending.take(pending.size - 1)
    dir_path = Project.join_path(root, rel)
    entries = Dir.list(dir_path)
    return error("cannot list #{dir_path}: #{entries.message}", kind: "skills.failed") if !entries.ok?

    for name in entries.unwrap!
      child_rel = "#{rel}/#{name}"
      child_path = Project.join_path(root, child_rel)
      stat = File.lstat(child_path)
      return error("cannot stat #{child_path}: #{stat.message}", kind: "skills.failed") if !stat.ok?

      entry_kind = stat.unwrap!.kind
      if entry_kind == "link"
        return error("symbolic link in skills/: #{child_rel}", kind: "skills.failed")
      elsif entry_kind == "directory"
        if !name.start_with?(".")
          pending = pending.push(child_rel)
        end
      elsif entry_kind == "file"
        if !name.start_with?(".") and markdown?(name)
          found = found.push(child_rel)
        end
      elsif markdown?(name)
        return error("#{child_rel} is not a regular file", kind: "skills.failed")
      end
    end
  end

  ok(found.sort)
end

def read_skill_file(folder: String, dir: String, file: String) -> Result[String]
  return error("unsafe skill path", kind: "skills.usage") if !safe_file?(dir) or !safe_file?(file)

  win = System.os() == "windows"
  skill_root = Path.real(Project.join_path(folder, "skills/#{dir}"))
  source = Project.join_path(folder, "skills/#{dir}/#{file}")
  linfo = File.lstat(source)
  return error("cannot read skill file: #{file}", kind: "skills.failed") if !linfo.ok? or linfo.unwrap!.kind != "file"

  real = Path.real(source)
  if !skill_root.ok? or !real.ok? or !Project.inside_dir?(skill_root.unwrap!, real.unwrap!, win)
    return error("skill file resolves outside the skill folder: #{file}", kind: "skills.failed")
  end

  bytes = read_bounded(real.unwrap!, Fetch.MAX_FILE_BYTES)
  return error("cannot read #{file}: #{bytes.message}", kind: "skills.failed") if !bytes.ok?

  text = String.from_bytes(bytes.unwrap!)
  return error("#{file} is not valid UTF-8", kind: "skills.failed") if !text.ok?

  ok(text.unwrap!)
end

def read_bounded(path: String, max_bytes: Int) -> Result[Bytes]
  File.open(path, "read") do |handle|
    pieces: List[Bytes] = []
    total = 0
    while true
      chunk = try File.read_bytes(handle, 65_536)
      break if chunk.empty?

      total += chunk.size
      return error("file exceeds #{max_bytes} bytes") if total > max_bytes

      pieces = pieces.push(chunk)
    end

    ok(Bytes.concat(pieces))
  end
end

def list_fallback_modules(project: Project.Project, cwd: String, entry: Project.Entry) -> Result[List[String]]
  scan_dir = Project.deps_folder(project, entry)
  if Project.in_place?(entry)
    scan_dir = try Project.in_place_folder(project, entry)
  end

  info = File.stat(scan_dir)
  return ok([]) if !info.ok? or info.unwrap!.kind != "directory"

  display = try Project.display_folder(project, cwd, entry)
  found: List[String] = []
  pending = [""]
  while !pending.empty?
    rel = pending[pending.size - 1]
    pending = pending.take(pending.size - 1)
    here = Project.join_path(scan_dir, rel)
    entries = Dir.list(here)
    return error("cannot list #{here}: #{entries.message}", kind: "skills.failed") if !entries.ok?

    for name in entries.unwrap!
      child_rel = name
      if !rel.empty?
        child_rel = "#{rel}/#{name}"
      end

      stat = File.lstat(Project.join_path(scan_dir, child_rel))
      next if !stat.ok?

      kind = stat.unwrap!.kind
      if kind == "directory"
        folded = name.upcase.downcase
        skip = name.start_with?(".") or folded == "_build" or (rel.empty? and SKIPPED_TOP.include?(folded))
        if !skip
          pending = pending.push(child_rel)
        end
      elsif kind == "file" and name.upcase.downcase.end_with?(".agc")
        found = found.push(Project.join_path(display, child_rel))
      end
    end
  end

  ok(found.sort)
end

def markdown?(name: String) -> Bool = name.upcase.downcase.end_with?(".md")

def one_line(text: String) -> String = text.replace("\r\n", " ").replace("\n", " ").strip

def hex4(code: Int) -> String
  d0 = HEX_DIGITS[(code / 4096) % 16]
  d1 = HEX_DIGITS[(code / 256) % 16]
  d2 = HEX_DIGITS[(code / 16) % 16]
  d3 = HEX_DIGITS[code % 16]
  "#{d0}#{d1}#{d2}#{d3}"
end
