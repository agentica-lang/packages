## Fetches skill Markdown of a git dependency at its locked commit (depth 1, bare temporary repository, `ls-tree` and
## `cat-file`, never a checkout) and caches one folder per commit and subdir under the user's cache directory (in
## `agentica-skills`, never inside `agentica`). A commit with no skills is cached as an empty folder so it is not
## fetched again.

import Project from "project"

## Maximum bytes per skill Markdown file (1 MiB).
MAX_FILE_BYTES = 1_048_576

## Maximum total bytes of skill Markdown per dependency (16 MiB).
MAX_TOTAL_BYTES = 16_777_216

## One skill Markdown blob to extract from a git commit tree.
struct Blob
  path: String
  oid: String
end

## Returns the cached folder of `entry`, fetching from git only when absent.
def ensure(entry: Project.Entry) -> Result[String]
  try validate_entry(entry)
  root = try cache_root()
  target = cache_folder(root, entry)
  existing = File.lstat(target)
  if existing.ok?
    return ok(target) if existing.unwrap!.kind == "directory"

    return error("cache entry #{target} is not a directory")
  end

  temp = try make_temp(root)
  done = fetch_into(temp, target, entry)
  remove_temp(temp)
  done
end

## Validates the git URL, commit, tag and subdir from `agentica.lock` so nothing can become a git option or unsafe path.
def validate_entry(entry: Project.Entry) -> Result[Void]
  try validate_url(entry.git)
  try validate_commit(entry.commit)
  if !entry.tag.empty?
    try validate_tag(entry.tag)
  end

  if !entry.subdir.empty?
    try validate_subdir(entry.subdir)
  end

  ok()
end

## Parses `git ls-tree -r -z -l <tree> -- skills` output and chooses regular `.md` files under lowercase `skills/`.
## Refuses symbolic links and submodules, unsafe paths, files over 1 MiB, totals over 16 MiB, and case collisions.
def plan_tree(listing: String) -> Result[List[Blob]]
  chosen: List[Blob] = []
  total = 0
  folded: Map[String, String] = {}
  for record in listing.split(NUL)
    next if record.empty?

    line = try parse_tree_line(record)
    parts = line.path.split("/")
    next if parts.empty? or parts[0] != "skills"

    return error("#{line.path} is a symbolic link or submodule in skills/") if LINK_MODES.include?(line.mode)

    next if parts.size < 2
    next if !FILE_MODES.include?(line.mode)
    next if hidden_part?(parts)

    name = parts[parts.size - 1]
    next if !markdown?(name)
    return error("#{line.path} is not a safe path") if !safe_tree_parts?(parts)

    return error("#{line.path} exceeds the #{MAX_FILE_BYTES}-byte limit") if line.size > MAX_FILE_BYTES

    total += line.size
    if total > MAX_TOTAL_BYTES
      return error("skill files exceed the #{MAX_TOTAL_BYTES}-byte total limit at #{line.path}")
    end

    key = line.path.upcase.downcase
    return error("#{folded[key]} and #{line.path} differ only in case") if folded.has_key?(key)

    folded = folded.put(key, line.path)
    chosen = chosen.push(Blob(path: line.path, oid: line.oid))
  end

  ok(chosen)
end

## The cache root folder for this package (`<cache_base>/agentica-skills`, never inside `agentica`).
def cache_root() -> Result[String]
  if System.os() == "windows"
    base = System.env("LOCALAPPDATA").unwrap_or("")
    return ok(Project.join_path(base, CACHE_DIR)) if Project.absolute_path?(base, true)

    return error("cannot determine cache folder: LOCALAPPDATA is not set")
  end

  xdg = System.env("XDG_CACHE_HOME").unwrap_or("")
  return ok(Project.join_path(xdg, CACHE_DIR)) if xdg.start_with?("/")

  home = System.env("HOME").unwrap_or("")
  return ok(Project.join_path(home, ".cache/#{CACHE_DIR}")) if !home.empty?

  error("cannot determine cache folder: set XDG_CACHE_HOME or HOME")
end

private

CACHE_DIR = "agentica-skills"
FS_TIMEOUT_MS = 60_000
GIT_TIMEOUT_MS = 120_000
START_TIMEOUT_MS = 10_000
CLOSE_TIMEOUT_MS = 5_000
CHUNK_BYTES = 65_536
TEMP_TRIES = 5
HELP_LIMIT = 400
PINNED = "refs/fetched/pin"
NUL = String.from_code(0)
MAX_TAG = 128
MAX_SUBDIR = 128
HEX = Set.new("0123456789abcdef".split(""))
TAG_CHARS = Set.new("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._+-".split(""))
SUBDIR_CHARS = Set.new("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-".split(""))
FILE_MODES = Set.new(["100644", "100755"])
LINK_MODES = Set.new(["120000", "160000"])
WINDOWS_DEVICES = Set.new([
  "con", "prn", "aux", "nul", "com1", "com2", "com3", "com4", "com5", "com6", "com7", "com8", "com9", "lpt1", "lpt2",
  "lpt3", "lpt4", "lpt5", "lpt6", "lpt7", "lpt8", "lpt9",
])

struct TreeLine
  mode: String
  oid: String
  size: Int
  path: String
end

struct GitOut
  status: Int
  stdout: Bytes
  stderr: String
end

def cache_folder(root: String, entry: Project.Entry) -> String
  key = entry.commit
  if !entry.subdir.empty?
    key = "#{entry.commit}@#{entry.subdir.replace("/", "@")}"
  end

  Project.join_path(root, key)
end

def validate_url(url: String) -> Result[Void]
  return error("git url is empty") if url.empty?
  return error("git url must not start with '-': #{url}") if url.start_with?("-")
  return error("git url contains a control character") if has_control_char?(url)

  if !url.start_with?("https://") and !url.start_with?("file://")
    return error("git url must start with https:// or file://: #{url}")
  end

  ok()
end

def validate_commit(commit: String) -> Result[Void]
  if (commit.length != 40 and commit.length != 64) or !commit.split("").all? { |c| HEX.include?(c) }
    return error("commit must be 40 or 64 lowercase hex digits: #{commit}")
  end

  ok()
end

def validate_tag(tag: String) -> Result[Void]
  letters = tag.split("")
  return error("tag length is out of range: #{tag}") if letters.size == 0 or letters.size > MAX_TAG

  if letters[0] == "-" or letters[0] == "." or tag.include?("..") or tag.end_with?(".")
    return error("tag is not a safe git tag name: #{tag}")
  end

  return error("tag contains disallowed characters: #{tag}") if !letters.all? { |c| TAG_CHARS.include?(c) }

  ok()
end

def validate_subdir(subdir: String) -> Result[Void]
  return error("subdir length is out of range: #{subdir}") if subdir.length == 0 or subdir.length > MAX_SUBDIR

  for part in subdir.split("/")
    return error("subdir has an empty or hidden segment: #{subdir}") if part.empty? or part.start_with?(".")
    return error("subdir segment ends in '.': #{subdir}") if part.end_with?(".")

    if !part.split("").all? { |c| SUBDIR_CHARS.include?(c) }
      return error("subdir contains disallowed characters: #{subdir}")
    end

    if WINDOWS_DEVICES.include?(part.split(".")[0].downcase) or part.upcase.downcase == "agc_libs"
      return error("subdir segment is reserved: #{subdir}")
    end
  end

  ok()
end

def has_control_char?(text: String) -> Bool
  for ch in text.split("")
    code = ch.code
    return true if code < 32 or (code >= 127 and code <= 159)
  end

  false
end

def markdown?(name: String) -> Bool = name.upcase.downcase.end_with?(".md")

def hidden_part?(parts: List[String]) -> Bool = parts.any? { |part| part.start_with?(".") }

def safe_tree_parts?(parts: List[String]) -> Bool
  for part in parts
    return false if part.empty? or part == "." or part == ".." or part.include?("\\") or part.include?(":")
    return false if has_control_char?(part)
  end

  true
end

def parse_tree_line(record: String) -> Result[TreeLine]
  tab = record.index_of("\t")
  return error("git ls-tree produced a line without a tab") if tab.none?

  head = record.slice(0, tab.unwrap!)
  fields = head.split(" ").filter { |field| !field.empty? }
  return error("git ls-tree produced #{fields.size} fields") if fields.size != 4

  path = record.slice(tab.unwrap! + 1, record.length - tab.unwrap! - 1)
  size = fields[3].to_i.unwrap_or(0)
  ok(TreeLine(mode: fields[0], oid: fields[2], size: size, path: path))
end

def make_temp(root: String) -> Result[String]
  try Dir.mkdir(root, FS_TIMEOUT_MS)
  failure = "no free temporary name"
  for _ in 0...TEMP_TRIES
    name = Project.join_path(root, ".tmp-#{System.pid()}-#{Random.int(0, 999_999_999)}")
    made = Dir.mkdir_private(name, FS_TIMEOUT_MS)
    return ok(name) if made.ok?

    failure = made.message
  end

  error("cannot create temporary cache folder: #{failure}")
end

def remove_temp(temp: String) -> Void
  # git writes read-only pack/object files, which Path.remove cannot delete on Windows without clearing +R first.
  if System.os() == "windows"
    pattern = Project.join_path(temp, "*").replace("/", "\\")
    spawned = Process.spawn_captured("attrib", ["-R", "/S", "/D", pattern], Process.Options(timeout_ms: FS_TIMEOUT_MS))
    if spawned.ok?
      child = spawned.unwrap!
      _ = Process.wait(child, FS_TIMEOUT_MS)
      Process.close(child)
    end
  end

  _ = Path.remove(temp, FS_TIMEOUT_MS)
end

def fetch_into(temp: String, target: String, entry: Project.Entry) -> Result[String]
  repo = Project.join_path(temp, "repo.git")
  files = Project.join_path(temp, "files")
  try init_repo(temp, repo, entry.commit)
  try fetch_commit_or_tag(temp, repo, entry)
  try verify_commit(temp, repo, entry)

  tree = entry.commit
  if !entry.subdir.empty?
    tree = "#{entry.commit}:#{entry.subdir}"
    try check_subdir_tree(temp, repo, tree)
  end

  listing = try git_text(temp, ["--git-dir=#{repo}", "ls-tree", "-r", "-z", "-l", tree, "--", "skills"])
  blobs = try plan_tree(listing)
  try Dir.mkdir(files, FS_TIMEOUT_MS)
  for blob in blobs
    data = try git_ok(temp, ["--git-dir=#{repo}", "cat-file", "blob", blob.oid])
    return error("#{blob.path} exceeds the #{MAX_FILE_BYTES}-byte limit") if data.size > MAX_FILE_BYTES

    try write_blob(Project.join_path(files, blob.path), data)
  end

  move_into_place(files, target)
end

def init_repo(temp: String, repo: String, commit: String) -> Result[Void]
  args = ["init", "--bare", "--quiet", "--template="]
  if commit.length == 64
    args = args.push("--object-format=sha256")
  end

  _ = try git_ok(temp, args.push("--").push(repo))
  ok()
end

def fetch_commit_or_tag(temp: String, repo: String, entry: Project.Entry) -> Result[Void]
  by_commit = run_git(
    temp,
    [
      "--git-dir=#{repo}",
      "fetch",
      "--quiet",
      "--depth=1",
      "--no-tags",
      "--no-recurse-submodules",
      "--",
      entry.git,
      "+#{entry.commit}:#{PINNED}",
    ],
  )

  return ok() if by_commit.ok? and by_commit.unwrap!.status == 0

  if !entry.tag.empty?
    by_tag = run_git(
      temp,
      [
        "--git-dir=#{repo}",
        "fetch",
        "--quiet",
        "--depth=1",
        "--no-tags",
        "--no-recurse-submodules",
        "--",
        entry.git,
        "+refs/tags/#{entry.tag}:#{PINNED}",
      ],
    )

    return ok() if by_tag.ok? and by_tag.unwrap!.status == 0
    return error(by_tag.message) if !by_tag.ok?

    return error("git fetch failed: #{brief(by_tag.unwrap!.stderr)}")
  end

  return error(by_commit.message) if !by_commit.ok?

  error("git fetch failed: #{brief(by_commit.unwrap!.stderr)}")
end

def verify_commit(temp: String, repo: String, entry: Project.Entry) -> Result[Void]
  peeled = try git_text(temp, ["--git-dir=#{repo}", "rev-parse", "--verify", "--quiet", "#{PINNED}^{commit}"])
  got = peeled.strip
  return ok() if got == entry.commit

  error("fetched commit #{got} does not match locked commit #{entry.commit}")
end

def check_subdir_tree(temp: String, repo: String, tree: String) -> Result[Void]
  kind = try git_text(temp, ["--git-dir=#{repo}", "cat-file", "-t", tree])
  return ok() if kind.strip == "tree"

  error("#{tree} is not a folder")
end

def write_blob(path: String, data: Bytes) -> Result[Void]
  parts = path.split("/")
  if parts.size > 1
    try Dir.mkdir(parts.take(parts.size - 1).join("/"), FS_TIMEOUT_MS)
  end

  File.open(path, "write", FS_TIMEOUT_MS) do |handle| File.write_bytes(handle, data, FS_TIMEOUT_MS) end
end

def move_into_place(files: String, target: String) -> Result[String]
  moved = Path.rename(files, target, FS_TIMEOUT_MS)
  return ok(target) if moved.ok?

  # Another concurrent run may have populated the exact same commit+subdir folder first.
  existing = File.lstat(target)
  return ok(target) if existing.ok? and existing.unwrap!.kind == "directory"

  error("cannot move fetched skills into cache #{target}: #{moved.message}")
end

def git_ok(temp: String, args: List[String]) -> Result[Bytes]
  ran = try run_git(temp, args)
  return error("git exited #{ran.status}: #{brief(ran.stderr)}") if ran.status != 0

  ok(ran.stdout)
end

def git_text(temp: String, args: List[String]) -> Result[String]
  data = try git_ok(temp, args)
  String.from_bytes(data)
end

def run_git(temp: String, args: List[String]) -> Result[GitOut]
  # `pgroup: true` detaches from any controlling terminal on POSIX; `GIT_TERMINAL_PROMPT=0` disables prompts on
  # all OSes.
  options = Process.Options(chdir: temp, env: {"GIT_TERMINAL_PROMPT": "0"}, timeout_ms: START_TIMEOUT_MS, pgroup: true)

  spawned = Process.spawn_captured("git", args, options)
  return error("cannot run git: #{spawned.message}") if !spawned.ok?

  child = spawned.unwrap!
  _ = Process.close_stdin(child, CLOSE_TIMEOUT_MS)
  done = finish_git(child)
  Process.close(child)
  done
end

def finish_git(child: Process) -> Result[GitOut]
  pieces: List[Bytes] = []
  total = 0
  finished = false
  while !finished
    chunk = Process.read_bytes(child, CHUNK_BYTES, GIT_TIMEOUT_MS)
    return error("cannot read git output: #{chunk.message}") if !chunk.ok?

    data = chunk.unwrap!
    finished = data.empty?
    if !finished
      total += data.size
      return error("git output exceeds #{MAX_TOTAL_BYTES} bytes") if total > MAX_TOTAL_BYTES

      pieces = pieces.push(data)
    end
  end

  out = Process.output(child, GIT_TIMEOUT_MS)
  return error("cannot finish reading git output: #{out.message}") if !out.ok?

  code = Process.wait(child, GIT_TIMEOUT_MS)
  return error("git timed out: #{code.message}") if !code.ok?

  ok(GitOut(status: code.unwrap!, stdout: Bytes.concat(pieces), stderr: out.unwrap!.stderr))
end

def brief(text: String) -> String
  clean = text.strip
  return clean.slice(0, HELP_LIMIT) if clean.length > HELP_LIMIT

  clean
end
