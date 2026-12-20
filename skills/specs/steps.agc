## Hermetic BDD steps for `skills.feature`. Each scenario runs in its own temporary folder (removed by `BDD.after`)
## with its own `XDG_CACHE_HOME` and `GIT_CONFIG_GLOBAL`, local git repositories and no network.

import BDD from "std/bdd"

def main() -> Void
  BDD.run([
    BDD.step("a fresh workspace", &fresh),
    BDD.step("a git repo {string} with tag {string} holding:", &git_repo),
    BDD.step("the project has the git dependency {string} from {string} tag {string} subdir {string}", &add_git_dep),
    BDD.step("the git repo {string} is removed", &remove_repo),
    BDD.step("installed deps {string} has {string} and {string}", &installed_deps),
    BDD.step("a git repo {string} with tag {string} having a symlink {string} to {string}", &git_repo_symlink),
    BDD.step("a local path dependency {string} with a symlink in skills", &local_symlink_dep),
    BDD.step("a local path dependency {string} with skills:", &local_skills_dep),
    BDD.step("requesting each unsafe file from {string} exits with {int}:", &unsafe_files),
    BDD.step("each hostile lock entry for {string} fails with exit {int} and its validation error:", &hostile_lock),
    BDD.step("a local path dependency {string} with invalid UTF-8 in SKILL.md", &invalid_utf8_dep),
    BDD.step("the project has a broken git dependency {string}", &broken_git_dep),
    BDD.step("the lock also has a transitive dependency {string}", &transitive_dep),
    BDD.step("a workspace with member {string} and app {string}", &make_workspace),
    BDD.step(
      "the app depends on workspace member {string}, path {string}, workspace dep {string} member {string}, and test dep {string}",
      &wire_workspace_app,
    ),
    BDD.step("I edit the workspace member {string} skill to {string}", &edit_member_skill),
    BDD.step("a local path dependency {string} with control bytes in SKILL.md", &control_dep),
    BDD.step("a local path dependency {string} with all description forms", &forms_dep),
    BDD.step("a git repo {string} with tag {string} where commit fetch is refused", &tag_only_repo),
    BDD.step("a git repo {string} with moved tag {string}", &moved_tag_repo),
    BDD.step("I run skills with {string}", &run_skills),
    BDD.step("I run skills from {string} with {string}", &run_skills_from),
    BDD.step("it exits with {int} and stdout is:", &check_exit_stdout),
    BDD.step("it exits with {int} and stdout includes {string}", &check_exit_stdout_includes),
    BDD.step("it exits with {int} and stderr includes {string}", &check_exit_stderr_includes),
    BDD.step("stdout includes {string}", &check_stdout_includes),
    BDD.step("stdout does not include {string}", &check_stdout_excludes),
    BDD.step("the cache sits under agentica-skills and not under agentica", &check_cache_place),
    BDD.step(
      "it exits with {int} and json package {int} has selector {string} file {string} and text includes {string}",
      &check_json_package,
    ),
    BDD.step(
      "it exits with {int} and json lists {int} packages with error on {string} and skill on {string}",
      &check_json_partial,
    ),
    BDD.step("it exits with {int} and stdout equals the escaped control text", &check_control_text),
    BDD.step("it exits with {int} and stdout is valid json with no raw control characters", &check_control_json),
  ])
end

private

ROOT = "root"
DEPS_TOML = "deps_toml"
LOCK_TOML = "lock_toml"
REPOS = "repos"
LAST_CODE = "last_code"
LAST_OUT = "last_out"
LAST_ERR = "last_err"
RUN_MS = 60_000

struct RunResult
  code: Int
  stdout: String
  stderr: String
end

def root_of(ctx: BDD.Context) -> String = JSON.string(BDD.get(ctx, ROOT).unwrap!).unwrap!

def git_env(root: String) -> Map[String, String]
  {
    "GIT_CONFIG_GLOBAL": "#{root}/gitconfig",
    "GIT_CONFIG_NOSYSTEM": "1",
    "GIT_AUTHOR_NAME": "Test",
    "GIT_AUTHOR_EMAIL": "test@example.invalid",
    "GIT_COMMITTER_NAME": "Test",
    "GIT_COMMITTER_EMAIL": "test@example.invalid",
    "GIT_TERMINAL_PROMPT": "0",
  }
end

def run_git(root: String, dir: String, args: List[String]) -> Result[String]
  child = try Process.spawn_captured(
    "git",
    args,
    Process.Options(chdir: dir, env: git_env(root), timeout_ms: RUN_MS, pgroup: true),
  )

  _ = Process.close_stdin(child, 5_000)
  out = Process.output(child, RUN_MS)
  code = Process.wait(child, RUN_MS)
  Process.close(child)
  done = try out
  status = try code
  return error("git #{args.join(" ")} exited #{status}: #{done.stderr}") if status != 0

  ok(done.stdout)
end

def write_at(path: String, text: String) -> Result[Void]
  parts = path.split("/")
  if parts.size > 1
    try Dir.mkdir(parts.take(parts.size - 1).join("/"))
  end

  File.write_text(path, text)
end

def write_bytes_at(path: String, data: Bytes) -> Result[Void]
  parts = path.split("/")
  if parts.size > 1
    try Dir.mkdir(parts.take(parts.size - 1).join("/"))
  end

  File.open(path, "write") do |handle| File.write_bytes(handle, data) end
end

def unescape(cell: String) -> String = cell.replace("\\n", "\n")

def fresh(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  base = System.env("TMPDIR").unwrap_or("/tmp")
  if base.empty?
    base = "/tmp"
  end

  folder = "#{base}/skills-bdd-#{System.pid()}-#{Random.int(0, 999_999_999)}"
  made = Dir.mkdir_private(folder)
  return BDD.assert(ctx, false, made.message) if !made.ok?

  _ = Dir.mkdir("#{folder}/project")
  _ = Dir.mkdir("#{folder}/cache")
  _ = Dir.mkdir("#{folder}/repos")
  _ = File.write_text("#{folder}/gitconfig", "")
  _ = File.write_text("#{folder}/project/agentica.toml", "name = \"demo\"\n\n[dependencies]\n")
  _ = File.write_text("#{folder}/project/agentica.lock", "version = 1\n")

  kept = BDD.set(ctx, ROOT, JSON.from(folder))
  kept = BDD.set(kept, DEPS_TOML, JSON.from(""))
  kept = BDD.set(kept, LOCK_TOML, JSON.from(""))
  kept = BDD.set(kept, REPOS, JSON.object({}))
  BDD.after(kept) do |_done| Path.remove(folder) end
end

def add_instead_of(root: String, name: String, bare_path: String) -> Result[Void]
  prev = File.read_text("#{root}/gitconfig").unwrap_or("")
  entry = "[url \"file://#{bare_path}\"]\n\tinsteadOf = https://example.invalid/owner/#{name}\n"
  File.write_text("#{root}/gitconfig", "#{prev}#{entry}")
end

def record_repo(ctx: BDD.Context, name: String, commit: String) -> BDD.Context
  repos = JSON.decode(BDD.get(ctx, REPOS).unwrap!, Map[String, String]).unwrap!
  BDD.set(ctx, REPOS, JSON.from(repos.put(name, commit)))
end

def repo_commit(ctx: BDD.Context, name: String) -> String
  repos = JSON.decode(BDD.get(ctx, REPOS).unwrap!, Map[String, String]).unwrap!
  repos[name]
end

def publish_repo(
  root: String,
  name: String,
  tag: String,
  files: List[List[String]],
  link: Optional[List[String]],
) -> Result[String]
  work = "#{root}/work-#{name}"
  bare = "#{root}/repos/#{name}.git"
  try Dir.mkdir(work)
  try run_git(root, work, ["init", "--quiet"])
  for row in files
    content = unescape(row[1])
    if !content.end_with?("\n")
      content = "#{content}\n"
    end

    try write_at("#{work}/#{row[0]}", content)
  end

  if link.some?
    pair = link.unwrap!
    target_path = "#{work}/#{pair[0]}"
    parts = target_path.split("/")
    try Dir.mkdir(parts.take(parts.size - 1).join("/"))
    try File.symlink(pair[1], target_path)
  end

  try run_git(root, work, ["add", "-A"])
  try run_git(root, work, ["commit", "--quiet", "-m", "init"])
  commit = (try run_git(root, work, ["rev-parse", "HEAD"])).strip
  try run_git(root, work, ["tag", tag])
  try run_git(root, root, ["clone", "--bare", "--quiet", work, bare])
  _ = Path.remove(work)
  try add_instead_of(root, name, bare)
  ok(commit)
end

def git_repo(ctx: BDD.Context, args: List[String]) -> BDD.Context
  root = root_of(ctx)
  rows = BDD.table(ctx).drop(1)
  case publish_repo(root, args[0], args[1], rows, none)
    ok(commit) -> record_repo(ctx, args[0], commit)
    error(e) -> BDD.assert(ctx, false, e.message)
  end
end

def git_repo_symlink(ctx: BDD.Context, args: List[String]) -> BDD.Context
  root = root_of(ctx)
  case publish_repo(root, args[0], args[1], [["a.agc", "# a\n"]], some([args[2], args[3]]))
    ok(commit) -> record_repo(ctx, args[0], commit)
    error(e) -> BDD.assert(ctx, false, e.message)
  end
end

def flush_project(ctx: BDD.Context, deps: String, lock: String) -> BDD.Context
  root = root_of(ctx)
  _ = File.write_text("#{root}/project/agentica.toml", "name = \"demo\"\n\n[dependencies]\n#{deps}")
  _ = File.write_text("#{root}/project/agentica.lock", "version = 1\n#{lock}")
  BDD.set(BDD.set(ctx, DEPS_TOML, JSON.from(deps)), LOCK_TOML, JSON.from(lock))
end

def add_git_dep(ctx: BDD.Context, args: List[String]) -> BDD.Context
  dep_name = args[0]
  repo_name = args[1]
  tag = args[2]
  subdir = args[3]
  commit = repo_commit(ctx, repo_name)
  url = "https://example.invalid/owner/#{repo_name}"
  sub_tom = ""
  sub_lock = ""
  if subdir != ""
    sub_tom = ", subdir = \"#{subdir}\""
    sub_lock = "subdir = \"#{subdir}\"\n"
  end

  deps = (
    "#{JSON.string(BDD.get(ctx, DEPS_TOML).unwrap!).unwrap!}#{dep_name} = { git = \"#{url}\", tag = \"#{tag}\"#{sub_tom} }\n"
  )

  lock = (
    "#{JSON.string(BDD.get(ctx, LOCK_TOML).unwrap!).unwrap!}\n[[package]]\nname = \"#{dep_name}\"\ngit = \"#{url}\"\n#{sub_lock}tag = \"#{tag}\"\ncommit = \"#{commit}\"\nhash = \"sha256:0000000000000000000000000000000000000000000000000000000000000000\"\n"
  )

  flush_project(ctx, deps, lock)
end

def broken_git_dep(ctx: BDD.Context, args: List[String]) -> BDD.Context
  root = root_of(ctx)
  dep_name = args[0]
  # Map to a nonexistent local path so git fails locally and never touches DNS or the network.
  _ = add_instead_of(root, "missing-repo", "#{root}/repos/missing-repo.git")
  url = "https://example.invalid/owner/missing-repo"
  commit = "1111111111111111111111111111111111111111"
  deps = "#{JSON.string(BDD.get(ctx, DEPS_TOML).unwrap!).unwrap!}#{dep_name} = { git = \"#{url}\", tag = \"v1\" }\n"
  lock = (
    "#{JSON.string(BDD.get(ctx, LOCK_TOML).unwrap!).unwrap!}\n[[package]]\nname = \"#{dep_name}\"\ngit = \"#{url}\"\ntag = \"v1\"\ncommit = \"#{commit}\"\nhash = \"sha256:0000000000000000000000000000000000000000000000000000000000000000\"\n"
  )

  flush_project(ctx, deps, lock)
end

def invalid_utf8_dep(ctx: BDD.Context, args: List[String]) -> BDD.Context
  root = root_of(ctx)
  folder = "#{root}/project/local-#{args[0]}"
  _ = write_at("#{folder}/agentica.toml", "name = \"#{args[0]}\"\n")
  _ = write_bytes_at("#{folder}/skills/bad/SKILL.md", Bytes.from_list([0xFF, 0xFE, 0x0A]).unwrap!)
  add_path_dep(ctx, args[0], "local-#{args[0]}")
end

def transitive_dep(ctx: BDD.Context, args: List[String]) -> BDD.Context
  dep_name = args[0]
  deps = JSON.string(BDD.get(ctx, DEPS_TOML).unwrap!).unwrap!
  lock = (
    "#{JSON.string(BDD.get(ctx, LOCK_TOML).unwrap!).unwrap!}\n[[package]]\nname = \"#{dep_name}\"\ngit = \"https://example.invalid/owner/trans\"\ntag = \"v1\"\ncommit = \"2222222222222222222222222222222222222222\"\nhash = \"sha256:0000000000000000000000000000000000000000000000000000000000000000\"\n"
  )

  flush_project(ctx, deps, lock)
end

def remove_repo(ctx: BDD.Context, args: List[String]) -> BDD.Context
  done = Path.remove("#{root_of(ctx)}/repos/#{args[0]}.git")
  BDD.assert(ctx, done.ok?, "cannot remove repo: #{done}")
end

def installed_deps(ctx: BDD.Context, args: List[String]) -> BDD.Context
  root = root_of(ctx)
  _ = write_at("#{root}/project/deps/#{args[0]}/#{args[1]}", "def a() -> Int = 1\n")
  _ = write_at("#{root}/project/deps/#{args[0]}/#{args[2]}", "def b() -> Int = 2\n")
  ctx
end

def add_path_dep(ctx: BDD.Context, name: String, rel_path: String) -> BDD.Context
  deps = "#{JSON.string(BDD.get(ctx, DEPS_TOML).unwrap!).unwrap!}#{name} = { path = \"#{rel_path}\" }\n"
  lock = (
    "#{JSON.string(BDD.get(ctx, LOCK_TOML).unwrap!).unwrap!}\n[[package]]\nname = \"#{name}\"\npath = \"#{rel_path}\"\n"
  )

  flush_project(ctx, deps, lock)
end

def local_symlink_dep(ctx: BDD.Context, args: List[String]) -> BDD.Context
  root = root_of(ctx)
  folder = "#{root}/project/local-#{args[0]}"
  _ = write_at("#{folder}/agentica.toml", "name = \"#{args[0]}\"\n")
  _ = write_at("#{folder}/outside.md", "# outside\n")
  _ = Dir.mkdir("#{folder}/skills/demo")
  _ = File.symlink("../../outside.md", "#{folder}/skills/demo/link.md")
  add_path_dep(ctx, args[0], "local-#{args[0]}")
end

def local_skills_dep(ctx: BDD.Context, args: List[String]) -> BDD.Context
  root = root_of(ctx)
  folder = "#{root}/project/local-#{args[0]}"
  _ = write_at("#{folder}/agentica.toml", "name = \"#{args[0]}\"\n")
  for row in BDD.table(ctx).drop(1)
    _ = write_at("#{folder}/#{row[0]}", unescape(row[1]))
  end

  add_path_dep(ctx, args[0], "local-#{args[0]}")
end

def control_dep(ctx: BDD.Context, args: List[String]) -> BDD.Context
  root = root_of(ctx)
  folder = "#{root}/project/local-#{args[0]}"
  _ = write_at("#{folder}/agentica.toml", "name = \"#{args[0]}\"\n")
  # "# Tables\r\nA\rB\t\x1b[31m\x7f\u0085"
  text = "# Tables\r\nA\rB\t#{String.from_code(27)}[31m#{String.from_code(127)}#{String.from_code(133)}"
  _ = write_bytes_at("#{folder}/skills/ctrl/SKILL.md", text.bytes)
  add_path_dep(ctx, args[0], "local-#{args[0]}")
end

def forms_dep(ctx: BDD.Context, args: List[String]) -> BDD.Context
  root = root_of(ctx)
  folder = "#{root}/project/local-#{args[0]}"
  _ = write_at("#{folder}/agentica.toml", "name = \"#{args[0]}\"\n")
  cases = ["one\n  two", "\n  one\n  two", ">+\n  one\n\n  two", "|-\n  one\n  two", "\"one\n  two\"", "'one two'"]

  for idx in 0...cases.size
    body = "---\ndescription: #{cases[idx]}\nname: demo\n---\n"
    _ = write_at("#{folder}/skills/s#{idx}/SKILL.md", body)
  end

  add_path_dep(ctx, args[0], "local-#{args[0]}")
end

def make_workspace(ctx: BDD.Context, args: List[String]) -> BDD.Context
  root = root_of(ctx)
  ws = "#{root}/wsroot"
  member = args[0]
  app = args[1]
  _ = write_at(
    "#{ws}/agentica.toml",
    "[workspace]\nrepository = \"https://example.invalid/owner/wsroot\"\nmembers = [\"#{member}\", \"#{app}\"]\n",
  )

  _ = write_at("#{ws}/#{member}/agentica.toml", "name = \"#{member}\"\n")
  _ = write_at("#{ws}/#{member}/skills/m/SKILL.md", "---\ndescription: Common skill\n---\n# Common\n")
  _ = write_at("#{ws}/local/agentica.toml", "name = \"local\"\n")
  _ = write_at("#{ws}/local/a.agc", "def a() -> Int = 1\n")
  _ = Dir.mkdir("#{ws}/#{app}/src")
  ctx
end

def wire_workspace_app(ctx: BDD.Context, args: List[String]) -> BDD.Context
  root = root_of(ctx)
  ws = "#{root}/wsroot"
  member = args[0]
  local_name = args[1]
  ws_dep = args[2]
  ws_member = args[3]
  test_dep = args[4]
  ws_commit = repo_commit(ctx, ws_dep)
  test_commit = repo_commit(ctx, test_dep)
  manifest = (
    "name = \"app\"\n\n[dependencies]\n#{member} = { git = \"https://example.invalid/owner/wsroot\", tag = \"c-1\", subdir = \"#{member}\" }\n#{local_name} = { path = \"../#{local_name}\" }\n#{ws_dep} = { git = \"https://example.invalid/owner/#{ws_dep}\", tag = \"ws-1\", workspace = true }\n#{test_dep} = { git = \"https://example.invalid/owner/#{test_dep}\", tag = \"t-1\", group = \"test\" }\n"
  )

  lock = (
    "version = 1\n\n[[package]]\nname = \"#{member}\"\ngit = \"https://example.invalid/owner/wsroot\"\nsubdir = \"#{member}\"\ntag = \"c-1\"\nworkspace = true\n\n[[package]]\nname = \"#{local_name}\"\npath = \"../#{local_name}\"\n\n[[package]]\nname = \"#{ws_dep}\"\ngit = \"https://example.invalid/owner/#{ws_dep}\"\ntag = \"ws-1\"\ncommit = \"#{ws_commit}\"\nrepository = \"https://example.invalid/owner/#{ws_dep}\"\n\n[[package]]\nname = \"#{ws_dep}/#{ws_member}\"\ngit = \"https://example.invalid/owner/#{ws_dep}\"\nsubdir = \"#{ws_member}\"\ntag = \"ws-1\"\ncommit = \"#{ws_commit}\"\nhash = \"sha256:0000000000000000000000000000000000000000000000000000000000000000\"\n\n[[package]]\nname = \"#{test_dep}\"\ngit = \"https://example.invalid/owner/#{test_dep}\"\ntag = \"t-1\"\ncommit = \"#{test_commit}\"\nhash = \"sha256:0000000000000000000000000000000000000000000000000000000000000000\"\n"
  )

  _ = write_at("#{ws}/app/agentica.toml", manifest)
  _ = write_at("#{ws}/app/agentica.lock", lock)
  ctx
end

def edit_member_skill(ctx: BDD.Context, args: List[String]) -> BDD.Context
  root = root_of(ctx)
  _ = write_at("#{root}/wsroot/#{args[0]}/skills/m/SKILL.md", "---\ndescription: Common skill\n---\n# #{args[1]}\n")
  ctx
end

def disable_protocol_v2(root: String) -> Void
  prev = File.read_text("#{root}/gitconfig").unwrap_or("")
  if !prev.include?("[protocol]")
    _ = File.write_text("#{root}/gitconfig", "#{prev}[protocol]\n\tversion = 0\n")
  end
end

def tag_only_repo(ctx: BDD.Context, args: List[String]) -> BDD.Context
  root = root_of(ctx)
  name = args[0]
  tag = args[1]
  work = "#{root}/work-#{name}"
  bare = "#{root}/repos/#{name}.git"
  _ = Dir.mkdir(work)
  _ = run_git(root, work, ["init", "--quiet"])
  _ = write_at("#{work}/skills/t/SKILL.md", "---\ndescription: TagOnly\n---\n# TagOnly\n")
  _ = run_git(root, work, ["add", "-A"])
  _ = run_git(root, work, ["commit", "--quiet", "-m", "tagged"])
  tagged_commit = run_git(root, work, ["rev-parse", "HEAD"]).unwrap!.strip
  # Annotated tag on a non-tip commit with protocol v0 and allow*SHA1InWant=false makes git refuse the commit fetch
  # so only the tag fallback succeeds.
  _ = run_git(root, work, ["tag", "-a", tag, "-m", "release"])
  _ = write_at("#{work}/skills/t/SKILL.md", "# Later\n")
  _ = run_git(root, work, ["add", "-A"])
  _ = run_git(root, work, ["commit", "--quiet", "-m", "later"])
  _ = run_git(root, root, ["clone", "--bare", "--quiet", work, bare])
  _ = run_git(root, bare, ["config", "uploadpack.allowAnySHA1InWant", "false"])
  _ = run_git(root, bare, ["config", "uploadpack.allowReachableSHA1InWant", "false"])
  _ = run_git(root, bare, ["config", "uploadpack.allowTipSHA1InWant", "false"])
  disable_protocol_v2(root)
  _ = Path.remove(work)
  _ = add_instead_of(root, name, bare)
  record_repo(ctx, name, tagged_commit)
end

def moved_tag_repo(ctx: BDD.Context, args: List[String]) -> BDD.Context
  root = root_of(ctx)
  name = args[0]
  tag = args[1]
  work = "#{root}/work-#{name}"
  bare = "#{root}/repos/#{name}.git"
  _ = Dir.mkdir(work)
  _ = run_git(root, work, ["init", "--quiet"])
  _ = write_at("#{work}/skills/m/SKILL.md", "# v1\n")
  _ = run_git(root, work, ["add", "-A"])
  _ = run_git(root, work, ["commit", "--quiet", "-m", "first"])
  first_commit = run_git(root, work, ["rev-parse", "HEAD"]).unwrap!.strip
  _ = write_at("#{work}/skills/m/SKILL.md", "# v2\n")
  _ = run_git(root, work, ["add", "-A"])
  _ = run_git(root, work, ["commit", "--quiet", "-m", "second"])
  _ = run_git(root, work, ["tag", tag])
  _ = run_git(root, root, ["clone", "--bare", "--quiet", work, bare])
  # Disable commit fetch so git falls back to the tag, which points to the second commit rather than first_commit.
  _ = run_git(root, bare, ["config", "uploadpack.allowAnySHA1InWant", "false"])
  _ = run_git(root, bare, ["config", "uploadpack.allowReachableSHA1InWant", "false"])
  _ = run_git(root, bare, ["config", "uploadpack.allowTipSHA1InWant", "false"])
  disable_protocol_v2(root)
  _ = Path.remove(work)
  _ = add_instead_of(root, name, bare)
  record_repo(ctx, name, first_commit)
end

def invoke_cli(root: String, chdir: String, arg_words: List[String]) -> Result[RunResult]
  cli = try Path.resolve("cli.agc")
  env = {
    "XDG_CACHE_HOME": "#{root}/cache",
    "LOCALAPPDATA": "#{root}/cache",
    "GIT_CONFIG_GLOBAL": "#{root}/gitconfig",
    "GIT_CONFIG_NOSYSTEM": "1",
  }

  child = try Process.spawn_captured(
    "agentica",
    [cli].concat(arg_words),
    Process.Options(chdir: chdir, env: env, timeout_ms: RUN_MS),
  )

  out = Process.output(child, RUN_MS)
  code = Process.wait(child, RUN_MS)
  Process.close(child)
  done = try out
  status = try code
  ok(RunResult(code: status, stdout: done.stdout, stderr: done.stderr))
end

def split_args(text: String) -> List[String]
  return [] if text.strip.empty?

  text.strip.split(" ")
end

def run_skills(ctx: BDD.Context, args: List[String]) -> BDD.Context
  root = root_of(ctx)
  run_in(ctx, "#{root}/project", split_args(args[0]))
end

def run_skills_from(ctx: BDD.Context, args: List[String]) -> BDD.Context
  root = root_of(ctx)
  run_in(ctx, "#{root}/wsroot/#{args[0]}", split_args(args[1]))
end

def run_in(ctx: BDD.Context, chdir: String, arg_words: List[String]) -> BDD.Context
  case invoke_cli(root_of(ctx), chdir, arg_words)
    ok(res) ->
      c = BDD.set(ctx, LAST_CODE, JSON.from(res.code))
      c = BDD.set(c, LAST_OUT, JSON.from(res.stdout))
      BDD.set(c, LAST_ERR, JSON.from(res.stderr))
    error(e) -> BDD.assert(ctx, false, e.message)
  end
end

def last_code(ctx: BDD.Context) -> Int = JSON.int(BDD.get(ctx, LAST_CODE).unwrap!).unwrap!

def last_out(ctx: BDD.Context) -> String = JSON.string(BDD.get(ctx, LAST_OUT).unwrap!).unwrap!

def last_err(ctx: BDD.Context) -> String = JSON.string(BDD.get(ctx, LAST_ERR).unwrap!).unwrap!

def check_exit_stdout(ctx: BDD.Context, args: List[String]) -> BDD.Context
  want_code = args[0].to_i!
  want_out = "#{BDD.doc_string(ctx)}\n"
  c = BDD.assert(
    ctx,
    last_code(ctx) == want_code,
    "expected exit #{want_code}, got #{last_code(ctx)} (stderr: #{last_err(ctx)})",
  )

  BDD.assert(c, last_out(ctx) == want_out, "expected stdout #{want_out.inspect}, got #{last_out(ctx).inspect}")
end

def check_exit_stdout_includes(ctx: BDD.Context, args: List[String]) -> BDD.Context
  want_code = args[0].to_i!
  c = BDD.assert(
    ctx,
    last_code(ctx) == want_code,
    "expected exit #{want_code}, got #{last_code(ctx)} (stderr: #{last_err(ctx)})",
  )

  BDD.assert(
    c,
    last_out(ctx).include?(args[1]),
    "expected stdout to include #{args[1].inspect}, got #{last_out(ctx).inspect}",
  )
end

def check_exit_stderr_includes(ctx: BDD.Context, args: List[String]) -> BDD.Context
  want_code = args[0].to_i!
  c = BDD.assert(
    ctx,
    last_code(ctx) == want_code,
    "expected exit #{want_code}, got #{last_code(ctx)} (stdout: #{last_out(ctx)}, stderr: #{last_err(ctx)})",
  )

  BDD.assert(
    c,
    last_err(ctx).include?(args[1]),
    "expected stderr to include #{args[1].inspect}, got #{last_err(ctx).inspect}",
  )
end

def check_stdout_includes(ctx: BDD.Context, args: List[String]) -> BDD.Context
  BDD.assert(
    ctx,
    last_out(ctx).include?(args[0]),
    "stdout #{last_out(ctx).inspect} did not include #{args[0].inspect}",
  )
end

def check_stdout_excludes(ctx: BDD.Context, args: List[String]) -> BDD.Context
  BDD.assert(ctx, !last_out(ctx).include?(args[0]), "stdout #{last_out(ctx).inspect} included #{args[0].inspect}")
end

def check_cache_place(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  root = root_of(ctx)
  own = Dir.list("#{root}/cache/agentica-skills")
  other = File.lstat("#{root}/cache/agentica")
  c = BDD.assert(ctx, own.ok? and !own.unwrap!.empty?, "expected entries in agentica-skills cache, got #{own}")
  BDD.assert(c, !other.ok?, "cache must not touch cache/agentica")
end

def check_json_package(ctx: BDD.Context, args: List[String]) -> BDD.Context
  want_code = args[0].to_i!
  idx = args[1].to_i!
  c = BDD.assert(ctx, last_code(ctx) == want_code, "expected exit #{want_code}, got #{last_code(ctx)}")
  parsed = JSON.parse(last_out(ctx))
  return BDD.assert(c, false, "invalid json: #{last_out(ctx)}") if !parsed.ok?

  root = parsed.unwrap!
  c = BDD.assert(c, JSON.int(JSON.get(root, "version").unwrap!).unwrap! == 1, "version != 1")
  c = BDD.assert(c, JSON.string(JSON.get(root, "command").unwrap!).unwrap! == "skills", "command != skills")
  pkgs = JSON.list(JSON.get(root, "packages").unwrap!).unwrap!
  pkg = pkgs[idx]
  sel = JSON.string(JSON.get(pkg, "selector").unwrap!).unwrap!
  file = JSON.string(JSON.get(pkg, "file").unwrap!).unwrap!
  text = JSON.string(JSON.get(pkg, "text").unwrap!).unwrap!
  c = BDD.assert(c, sel == args[2], "selector was #{sel}")
  c = BDD.assert(c, file == args[3], "file was #{file}")
  BDD.assert(c, text.include?(args[4]), "text was #{text}")
end

def check_json_partial(ctx: BDD.Context, args: List[String]) -> BDD.Context
  want_code = args[0].to_i!
  want_count = args[1].to_i!
  c = BDD.assert(ctx, last_code(ctx) == want_code, "expected exit #{want_code}, got #{last_code(ctx)}")
  parsed = JSON.parse(last_out(ctx))
  return BDD.assert(c, false, "invalid json: #{last_out(ctx)}") if !parsed.ok?

  pkgs = JSON.list(JSON.get(parsed.unwrap!, "packages").unwrap!).unwrap!
  c = BDD.assert(c, pkgs.size == want_count, "expected #{want_count} packages, got #{pkgs.size}")
  bad_ok = false
  good_ok = false
  for pkg in pkgs
    name = JSON.string(JSON.get(pkg, "name").unwrap!).unwrap!
    err = JSON.string(JSON.get(pkg, "error").unwrap!).unwrap!
    if name == args[2]
      bad_ok = !err.empty?
    elsif name == args[3]
      skills = JSON.list(JSON.get(pkg, "skills").unwrap!).unwrap!
      good_ok = !skills.empty? and err.empty?
    end
  end

  BDD.assert(BDD.assert(c, bad_ok, "expected error on #{args[2]}"), good_ok, "expected skill on #{args[3]}")
end

def unsafe_files(ctx: BDD.Context, args: List[String]) -> BDD.Context
  root = root_of(ctx)
  checked = ctx
  for row in BDD.table(ctx).drop(1)
    res = invoke_cli(root, "#{root}/project", [args[0], row[0]]).unwrap!
    checked = BDD.assert(
      checked,
      res.code == args[1].to_i! and res.stderr.include?("Markdown"),
      "file #{row[0].inspect} gave exit #{res.code} (out: #{res.stdout}, err: #{res.stderr})",
    )
  end

  checked
end

def hostile_lock(ctx: BDD.Context, args: List[String]) -> BDD.Context
  root = root_of(ctx)
  checked = ctx
  for row in BDD.table(ctx).drop(1)
    url = row[0]
    tag = row[1]
    commit = row[2]
    _ = File.write_text(
      "#{root}/project/agentica.toml",
      "name = \"demo\"\n\n[dependencies]\n#{args[0]} = { git = \"https://example.invalid/owner/repo\", tag = \"v1\" }\n",
    )

    _ = File.write_text(
      "#{root}/project/agentica.lock",
      "version = 1\n\n[[package]]\nname = \"#{args[0]}\"\ngit = \"#{url}\"\ntag = \"#{tag}\"\ncommit = \"#{commit}\"\nhash = \"sha256:0000000000000000000000000000000000000000000000000000000000000000\"\n",
    )

    res = invoke_cli(root, "#{root}/project", [args[0]]).unwrap!
    checked = BDD.assert(
      checked,
      res.code == args[1].to_i! and res.stderr.include?(row[3]),
      "hostile (#{url}, #{tag}, #{commit}) gave exit #{res.code} (err: #{res.stderr})",
    )
  end

  checked
end

def check_control_text(ctx: BDD.Context, args: List[String]) -> BDD.Context
  want = "ctrl@path\n# Tables\nA\\u000DB\t\\u001B[31m\\u007F\\u0085"
  c = BDD.assert(ctx, last_code(ctx) == args[0].to_i!, "exit was #{last_code(ctx)}")
  BDD.assert(c, last_out(ctx) == want, "expected #{want.inspect}, got #{last_out(ctx).inspect}")
end

def check_control_json(ctx: BDD.Context, args: List[String]) -> BDD.Context
  out = last_out(ctx)
  c = BDD.assert(ctx, last_code(ctx) == args[0].to_i!, "exit was #{last_code(ctx)}")
  c = BDD.assert(c, JSON.parse(out).ok?, "invalid json: #{out}")
  clean = true
  for ch in out.split("")
    code = ch.code
    if (code < 32 and code != 10 and code != 9) or (code >= 127 and code <= 159)
      clean = false
    end
  end

  BDD.assert(c, clean, "raw control char in json output: #{out.inspect}")
end
