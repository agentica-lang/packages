## Finds the nearest `agentica.toml` upward from a working folder and reads the project's direct dependencies (including
## the test group) and workspace dependency members from `agentica.lock`, sorted by name.

import Toml from "std/toml"

## One locked direct dependency or workspace dependency member.
struct Entry
  name: String
  git: String
  subdir: String
  tag: String
  ref: String
  version: String
  commit: String
  path: String
  workspace: Bool
end

## The loaded project: its manifest folder, optional workspace root folder, and sorted entries.
struct Project
  root: String
  workspace_root: String
  entries: List[Entry]
end

## Finds the project containing `start_dir` and loads its direct locked dependencies.
def load(start_dir: String) -> Result[Project]
  root = try find_project_root(start_dir)
  manifest_path = join_path(root, MANIFEST)
  manifest_text = try File.read_text(manifest_path)
  direct = try parse_manifest_deps(manifest_text)
  return ok(Project(root: root, workspace_root: "", entries: [])) if direct.empty?

  lock_path = join_path(root, LOCK)
  lock_stat = File.lstat(lock_path)
  return error("agentica.lock is missing in #{root}; run agentica install") if !lock_stat.ok?

  return error("#{lock_path} is not a regular file") if lock_stat.unwrap!.kind != "file"

  lock_text = try File.read_text(lock_path)
  entries = try parse_lock(lock_text, direct)
  ws_root = ""
  if entries.any? { |entry| entry.workspace }
    ws_root = find_workspace_root(root)
  end

  ok(Project(root: root, workspace_root: ws_root, entries: entries))
end

## Parses `[dependencies]` names (including `group = "test"`) from `agentica.toml` text.
def parse_manifest_deps(text: String) -> Result[Set[String]]
  doc = try Toml.parse(text)
  case doc
    Toml.Value.Table(root) ->
      return ok(Set.new([])) if !root.has_key?("dependencies")

      case root["dependencies"]
        Toml.Value.Table(deps) -> ok(Set.new(deps.keys))
        _ -> error("agentica.toml: dependencies must be a table")
      end

    _ -> error("agentica.toml: expected a TOML table")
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
          return ok([]) if !root.has_key?("package")

          case root["package"]
            Toml.Value.Array(items) -> collect_entries(items, direct)
            _ -> error("agentica.lock: package must be an array of tables")
          end

        _ -> error("agentica.lock: unsupported lock version (expected 1)")
      end

    _ -> error("agentica.lock: expected a TOML table")
  end
end

## The version label printed after `@`: `workspace`, `path`, the tag, or the first 12 characters of the commit.
def version_label(entry: Entry) -> String
  return "workspace" if entry.workspace
  return "path" if !entry.path.empty?
  return entry.tag if !entry.tag.empty?
  return entry.commit.slice(0, SHORT_COMMIT) if entry.commit.length >= SHORT_COMMIT
  return entry.commit if !entry.commit.empty?
  return entry.ref if !entry.ref.empty?

  entry.version
end

## Whether the dependency lives in place on disk (path dependency or local workspace member).
def in_place?(entry: Entry) -> Bool = entry.workspace or !entry.path.empty?

## The namespace before the first `/` of a lock name, or `""`.
def namespace(name: String) -> String
  at = name.index_of("/")
  return "" if at.none?

  name.slice(0, at.unwrap!)
end

## The on-disk folder for an in-place dependency (path or local workspace member).
def in_place_folder(project: Project, entry: Entry) -> Result[String]
  if entry.workspace
    if project.workspace_root.empty?
      return error("#{entry.name} is a workspace member, but no enclosing workspace was found")
    end

    return error("#{entry.name} is a workspace member with no subdir") if entry.subdir.empty?

    return ok(join_path(project.workspace_root, entry.subdir))
  end

  return ok(entry.path) if absolute_path?(entry.path, windows?())

  ok(join_path(project.root, entry.path))
end

## The display path for an in-place or `deps/` folder relative to `cwd` when inside `project.root`.
def display_folder(project: Project, cwd: String, entry: Entry) -> Result[String]
  same = same_dir?(cwd, project.root)
  if !in_place?(entry)
    return ok("deps/#{entry.name}") if same

    return ok(join_path(project.root, "deps/#{entry.name}"))
  end

  if !entry.workspace
    return ok(entry.path) if same or absolute_path?(entry.path, windows?())

    return ok(join_path(project.root, entry.path))
  end

  in_place_folder(project, entry)
end

## The on-disk `deps/<name>` folder for a git dependency.
def deps_folder(project: Project, entry: Entry) -> String = join_path(project.root, "deps/#{entry.name}")

## Joins two path segments with `/`.
def join_path(left: String, right: String) -> String
  return right if left.empty?
  return left if right.empty?
  return "#{left}#{right}" if left.end_with?("/") or (windows?() and left.end_with?("\\"))

  "#{left}/#{right}"
end

## Whether `path` is absolute for the host OS.
def absolute_path?(path: String, win: Bool) -> Bool
  return false if path.empty?
  return true if path.start_with?("/")
  return false if !win
  return true if path.start_with?("\\")

  (
    path.length >= 3 and
    ascii_letter?(path.slice(0, 1)) and
    path.slice(1, 1) == ":" and
    (path.slice(2, 1) == "/" or path.slice(2, 1) == "\\")
  )
end

## Whether `child` is strictly inside `root` (both canonical paths).
def inside_dir?(root: String, child: String, win: Bool) -> Bool
  clean_root = normalize_slashes(root, win)
  clean_child = normalize_slashes(child, win)
  if clean_root.length > 1 and clean_root.end_with?("/") and !(win and clean_root.length == 3)
    clean_root = clean_root.slice(0, clean_root.length - 1)
  end

  return clean_child.start_with?(clean_root) and clean_child.length > clean_root.length if clean_root.end_with?("/")

  clean_child.start_with?("#{clean_root}/")
end

private

MANIFEST = "agentica.toml"
LOCK = "agentica.lock"
SHORT_COMMIT = 12
LETTERS = Set.new("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ".split(""))

def windows?() -> Bool = System.os() == "windows"

def ascii_letter?(ch: String) -> Bool = LETTERS.include?(ch)

def normalize_slashes(path: String, win: Bool) -> String
  return path.replace("\\", "/") if win

  path
end

def same_dir?(left: String, right: String) -> Bool
  a = Path.real(left).unwrap_or(left)
  b = Path.real(right).unwrap_or(right)
  a == b
end

def find_project_root(start_dir: String) -> Result[String]
  current = try Path.resolve(start_dir)
  win = windows?()
  while true
    candidate = join_path(current, MANIFEST)
    info = File.lstat(candidate)
    if info.ok?
      return ok(current) if info.unwrap!.kind == "file"

      return error("#{candidate} is not a regular file")
    end

    up = parent_dir(current, win)
    return error("no #{MANIFEST} found in #{start_dir} or any parent folder") if up == current

    current = up
  end

  error("no #{MANIFEST} found")
end

def parent_dir(path: String, win: Bool) -> String
  clean = normalize_slashes(path, win)
  while clean.length > 1 and clean.end_with?("/")
    break if win and clean.length == 3 and clean.slice(1, 1) == ":"

    clean = clean.slice(0, clean.length - 1)
  end

  return clean if clean == "/" or (win and clean.length == 3 and clean.end_with?(":/"))

  parts = clean.split("/")
  return clean if parts.size <= 1

  head = parts.take(parts.size - 1).join("/")
  return "/" if head.empty? and clean.start_with?("/")
  return "#{head}/" if win and head.length == 2 and head.end_with?(":")

  head
end

def find_workspace_root(project_root: String) -> String
  win = windows?()
  # A folder directly inside `deps` is an installed package, never a workspace member.
  parent = parent_dir(project_root, win)
  return "" if last_segment(parent, win) == "deps"

  current = project_root
  rel_parts: List[String] = []
  while true
    manifest_path = join_path(current, MANIFEST)
    text = File.read_text(manifest_path)
    if text.ok?
      members = workspace_members(text.unwrap!)
      if members.some?
        rel = rel_parts.join("/")
        return current if rel.empty? or members.unwrap!.include?(rel)

        return ""
      end
    end

    up = parent_dir(current, win)
    break if up == current

    rel_parts = [last_segment(current, win)].concat(rel_parts)
    current = up
  end

  ""
end

def last_segment(path: String, win: Bool) -> String
  clean = normalize_slashes(path, win)
  while clean.length > 1 and clean.end_with?("/")
    clean = clean.slice(0, clean.length - 1)
  end

  parts = clean.split("/")
  parts[parts.size - 1]
end

def workspace_members(text: String) -> Optional[List[String]]
  doc = Toml.parse(text)
  return none if !doc.ok?

  case doc.unwrap!
    Toml.Value.Table(root) ->
      return none if !root.has_key?("workspace")

      case root["workspace"]
        Toml.Value.Table(ws) ->
          return none if !ws.has_key?("members")

          case ws["members"]
            Toml.Value.Array(items) ->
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

        _ -> none
      end

    _ -> none
  end
end

def collect_entries(items: List[Toml.Value], direct: Set[String]) -> Result[List[Entry]]
  by_name: Map[String, Entry] = {}
  for index in 0...items.size
    case items[index]
      Toml.Value.Table(fields) ->
        name = try required_str(fields, "name", index)
        repository = try optional_str(fields, "repository", index)
        # Workspace dependency root entries hold no files; their members are listed as `name/subdir`.
        next if !repository.empty?
        next if !direct.include?(name) and !direct.include?(namespace(name))

        entry = Entry(
          name: name,
          git: try optional_str(fields, "git", index),
          subdir: try optional_str(fields, "subdir", index),
          tag: try optional_str(fields, "tag", index),
          ref: try optional_str(fields, "ref", index),
          version: try optional_str(fields, "version", index),
          commit: try optional_str(fields, "commit", index),
          path: try optional_str(fields, "path", index),
          workspace: try optional_bool(fields, "workspace", index),
        )

        by_name = by_name.put(name, entry)
      _ -> return error("agentica.lock: package[#{index}] must be a table")
    end
  end

  sorted: List[Entry] = []
  for name in by_name.keys.sort
    sorted = sorted.push(by_name[name])
  end

  ok(sorted)
end

def required_str(fields: Map[String, Toml.Value], key: String, index: Int) -> Result[String]
  return error("agentica.lock: package[#{index}].#{key} is missing") if !fields.has_key?(key)

  case fields[key]
    Toml.Value.Str(value) -> ok(value)
    _ -> error("agentica.lock: package[#{index}].#{key} must be a string")
  end
end

def optional_str(fields: Map[String, Toml.Value], key: String, index: Int) -> Result[String]
  return ok("") if !fields.has_key?(key)

  case fields[key]
    Toml.Value.Str(value) -> ok(value)
    _ -> error("agentica.lock: package[#{index}].#{key} must be a string")
  end
end

def optional_bool(fields: Map[String, Toml.Value], key: String, index: Int) -> Result[Bool]
  return ok(false) if !fields.has_key?(key)

  case fields[key]
    Toml.Value.Bool(value) -> ok(value)
    _ -> error("agentica.lock: package[#{index}].#{key} must be a boolean")
  end
end
