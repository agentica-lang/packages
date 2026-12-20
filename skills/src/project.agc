## Finds the nearest `agentica.toml` upward from a working folder and reads the project's direct dependencies (including
## the test group) and workspace dependency members from `agentica.lock`, sorted by name.

import Toml from "std/toml"

struct Entry
  name: String
  git: String
  subdir: String
  tag: String
  commit: String
  path: String
  workspace: Bool
end

struct Project
  root: String
  workspace_root: String
  entries: List[Entry]
end

## Finds the project containing `start_dir` and loads its direct locked dependencies.
def load(start_dir: String) -> Result[Project]
  root = try find_project_root(start_dir)
  manifest_text = try File.read_text(try Path.join([root, MANIFEST]))
  direct = try parse_manifest_deps(manifest_text)
  return ok(Project(root: root, workspace_root: "", entries: [])) if direct.empty?

  lock_path = try Path.join([root, LOCK])
  lock_stat = File.lstat(lock_path)
  return error("agentica.lock is missing in #{root}; run agentica install") if !lock_stat.ok?
  return error("#{lock_path} is not a regular file") if lock_stat.unwrap!.kind != "file"

  entries = try parse_lock(try File.read_text(lock_path), direct)
  ws_root = ""
  if entries.any? { |entry| entry.workspace }
    ws_root = find_workspace_root(root)
  end

  ok(Project(root: root, workspace_root: ws_root, entries: entries))
end

## Parses `[dependencies]` names (including `group = "test"`) from `agentica.toml` text.
def parse_manifest_deps(text: String) -> Result[Set[String]]
  doc = try Toml.parse(text)
  case Toml.get(doc, "dependencies")
    ok(Toml.Value.Table(deps)) -> ok(Set.new(deps.keys))
    ok(_) -> error("agentica.toml: dependencies must be a table")
    error(_) -> ok(Set.new([]))
  end
end

## Parses `agentica.lock` (`version = 1`) and returns direct dependencies and workspace dependency members, sorted.
def parse_lock(text: String, direct: Set[String]) -> Result[List[Entry]]
  doc = try Toml.parse(text)
  case doc
    Toml.Value.Table(root) ->
      return error("agentica.lock: missing version") if !root.has_key?("version")

      case root["version"]
        Toml.Value.Int(v) if v == 1 ->
          items: List[Toml.Value] = []
          if root.has_key?("package")
            case root["package"]
              Toml.Value.Array(found) -> items = found
              _ -> return error("agentica.lock: package must be an array of tables")
            end
          end

          collect_entries(items, direct)
        _ -> error("agentica.lock: unsupported lock version (expected 1)")
      end

    _ -> error("agentica.lock: expected a TOML table")
  end
end

def version_label(entry: Entry) -> String
  return "workspace" if entry.workspace
  return "path" if !entry.path.empty?
  return entry.tag if !entry.tag.empty?
  return entry.commit.slice(0, SHORT_COMMIT) if entry.commit.length > SHORT_COMMIT

  entry.commit
end

def in_place?(entry: Entry) -> Bool = entry.workspace or !entry.path.empty?

def namespace(name: String) -> String
  at = name.index_of("/")
  return "" if at.none?

  name.slice(0, at.unwrap!)
end

## On-disk folder for an in-place dependency (path or local workspace member).
def in_place_folder(project: Project, entry: Entry) -> Result[String]
  if entry.workspace
    if project.workspace_root.empty?
      return error("#{entry.name} is a workspace member, but no enclosing workspace was found")
    end

    return error("#{entry.name} is a workspace member with no subdir") if entry.subdir.empty?

    return Path.join([project.workspace_root, entry.subdir])
  end

  ok(Path.join([project.root, entry.path]).unwrap_or(entry.path))
end

## Display path for an in-place or `deps/` folder, relative to `cwd` when run at `project.root`.
def display_folder(project: Project, cwd: String, entry: Entry) -> Result[String]
  same = same_dir?(cwd, project.root)
  if !in_place?(entry)
    return ok("deps/#{entry.name}") if same

    return Path.join([project.root, "deps", entry.name])
  end

  if !entry.workspace
    return ok(entry.path) if same

    return ok(Path.join([project.root, entry.path]).unwrap_or(entry.path))
  end

  in_place_folder(project, entry)
end

def deps_folder(project: Project, entry: Entry) -> Result[String] = Path.join([project.root, "deps", entry.name])

def absolute_path?(path: String) -> Bool = !path.empty? and !Path.join([".", path]).ok?

## Whether canonical `child` lies strictly inside canonical `root`.
def inside_dir?(root: String, child: String) -> Bool
  clean_root = slashes(root)
  clean_child = slashes(child)
  if clean_root.length > 1 and clean_root.end_with?("/") and !(windows?() and clean_root.length == 3)
    clean_root = clean_root.slice(0, clean_root.length - 1)
  end

  return clean_child.start_with?(clean_root) and clean_child.length > clean_root.length if clean_root.end_with?("/")

  clean_child.start_with?("#{clean_root}/")
end

def markdown?(name: String) -> Bool = name.upcase.downcase.end_with?(".md")

def control_char?(code: Int) -> Bool = code < 32 or (code >= 127 and code <= 159)

def has_control_char?(text: String) -> Bool = text.split("").any? { |ch| control_char?(ch.code) }

private

MANIFEST = "agentica.toml"
LOCK = "agentica.lock"
SHORT_COMMIT = 12

def windows?() -> Bool = System.os() == "windows"

def slashes(path: String) -> String
  return path.replace("\\", "/") if windows?()

  path
end

def same_dir?(left: String, right: String) -> Bool
  Path.real(left).unwrap_or(left) == Path.real(right).unwrap_or(right)
end

def parent_of(path: String) -> Result[String] = Path.resolve(try Path.join([path, ".."]))

def last_part(path: String) -> String
  clean = slashes(path)
  while clean.length > 1 and clean.end_with?("/")
    clean = clean.slice(0, clean.length - 1)
  end

  parts = clean.split("/")
  parts[parts.size - 1]
end

def find_project_root(start_dir: String) -> Result[String]
  current = try Path.resolve(start_dir)
  while true
    candidate = try Path.join([current, MANIFEST])
    info = File.lstat(candidate)
    if info.ok?
      return ok(current) if info.unwrap!.kind == "file"

      return error("#{candidate} is not a regular file")
    end

    up = try parent_of(current)
    return error("no #{MANIFEST} found in #{start_dir} or any parent folder") if up == current

    current = up
  end

  error("no #{MANIFEST} found")
end

def find_workspace_root(project_root: String) -> String
  # A folder directly inside `deps` is an installed package, never a workspace member.
  parent = parent_of(project_root).unwrap_or("")
  return "" if last_part(parent) == "deps"

  current = project_root
  rel_parts: List[String] = []
  while true
    text = File.read_text(Path.join([current, MANIFEST]).unwrap_or(""))
    if text.ok?
      members = workspace_members(text.unwrap!)
      if members.some?
        rel = rel_parts.join("/")
        return current if rel.empty? or members.unwrap!.include?(rel)

        return ""
      end
    end

    up = parent_of(current).unwrap_or(current)
    break if up == current

    rel_parts = [last_part(current)].concat(rel_parts)
    current = up
  end

  ""
end

def workspace_members(text: String) -> Optional[List[String]]
  doc = Toml.parse(text)
  return none if !doc.ok?

  case Toml.get(doc.unwrap!, "workspace.members")
    ok(Toml.Value.Array(items)) ->
      names: List[String] = []
      for item in items
        case item
          Toml.Value.Str(member) -> names = names.push(member)
          _ -> return none
        end
      end

      some(names)
    _ -> none
  end
end

def collect_entries(items: List[Toml.Value], direct: Set[String]) -> Result[List[Entry]]
  by_name: Map[String, Entry] = {}
  matched: Set[String] = Set.new([])
  for index in 0...items.size
    case items[index]
      Toml.Value.Table(fields) ->
        name = try toml_str(fields, "name", index, true)
        repository = try toml_str(fields, "repository", index, false)
        # Workspace dependency root entries hold no files; their members are listed as `name/subdir`.
        next if !repository.empty?

        ns = namespace(name)
        next if !direct.include?(name) and !direct.include?(ns)

        if direct.include?(name)
          matched = matched.add(name)
        else
          matched = matched.add(ns)
        end

        entry = Entry(
          name: name,
          git: try toml_str(fields, "git", index, false),
          subdir: try toml_str(fields, "subdir", index, false),
          tag: try toml_str(fields, "tag", index, false),
          commit: try toml_str(fields, "commit", index, false),
          path: try toml_str(fields, "path", index, false),
          workspace: try toml_bool(fields, "workspace", index),
        )

        by_name = by_name.put(name, entry)
      _ -> return error("agentica.lock: package[#{index}] must be a table")
    end
  end

  for dep in direct.to_a.sort
    return error("agentica.lock is missing #{dep}; run agentica update") if !matched.include?(dep)
  end

  sorted: List[Entry] = []
  for name in by_name.keys.sort
    sorted = sorted.push(by_name[name])
  end

  ok(sorted)
end

def toml_str(fields: Map[String, Toml.Value], key: String, index: Int, required: Bool) -> Result[String]
  if !fields.has_key?(key)
    return error("agentica.lock: package[#{index}].#{key} is missing") if required

    return ok("")
  end

  case fields[key]
    Toml.Value.Str(value) -> ok(value)
    _ -> error("agentica.lock: package[#{index}].#{key} must be a string")
  end
end

def toml_bool(fields: Map[String, Toml.Value], key: String, index: Int) -> Result[Bool]
  return ok(false) if !fields.has_key?(key)

  case fields[key]
    Toml.Value.Bool(value) -> ok(value)
    _ -> error("agentica.lock: package[#{index}].#{key} must be a boolean")
  end
end
