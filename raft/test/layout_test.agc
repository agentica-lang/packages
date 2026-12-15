# The layers of src/: the core is pure and imports only itself, `types` and `ports`; the shell (the actor) imports the
# core and the ports; the adapters fill the ports and import neither (`adapters/record` fills none: it is the pure
# format of the disk log); `raft.agc` puts them together; `conformance.agc` is public, for the storages of others, and
# imports the ports and the types. Paths are relative to raft/, where `agentica test` runs.
#
# `ports` imports `core/log` (for `Saved`, which holds a `Log`) and the core imports `ports`: that is intended, and
# there is no cycle as `log` imports only `types`. `Saved` cannot move to `types` for the same reason.
private

SRC = "src"
# A new file of src/ is added to the list of its folder (or to ROOT_FILES, with the rule that its imports must follow).
ROOT_FILES = ["types", "ports", "raft", "conformance", "disk", "memnet", "memstore", "net"]
CORE_FILES = [
  "calls", "compaction", "core", "election", "log", "members", "node", "reads", "replication", "rng", "rpc",
  "snapshots", "versions",
]
SHELL_FILES = ["effects", "held", "inbound", "mailbox", "member"]
ADAPTER_FILES = [
  "chunked_io",
  "commit",
  "disk",
  "framed",
  "identity",
  "keeper",
  "memnet",
  "memstore",
  "net",
  "outbox",
  "record",
  "registry",
  "segments",
  "snapshot",
  "ticks",
  "vote",
]
# What a pure module never touches: tasks, channels, tables, clocks, files, entropy and actors. They are builtins, so
# no import shows them.
IMPURE = ["Task.", "Channel", "ATS", "Time.", "File.", "Random.", "Actor"]
# The public paths of the adapters (`pkg/raft/net`, ...): a file at the root that does nothing but re-export.
PUBLIC_PATHS = ["disk", "memnet", "memstore", "net"]
# What an adapter may reach: its own folder, the ports it fills, the types, and the log that a store reads.
ADAPTER_IMPORTS = ["adapters/", "ports", "types", "core/log"]

def agc_files(dir: String) -> Result[List[String]]
  found: List[String] = []
  for name in try Dir.list(dir)
    path = "#{dir}/#{name}"
    if (try File.stat(path)).kind == "file"
      if name.end_with?(".agc")
        found = found.push(path)
      end
    else
      found = found + try agc_files(path)
    end
  end

  ok(found)
end

# The path ends the import, on the line of `import` or on the `}` that closes a list of names that the
# formatter wrapped.
def import_specs(text: String) -> List[String]
  lines = text.split("\n").select { |line| line.start_with?("import ") or line.start_with?("} from ") }
  lines.select { |line| line.include?("\"") }.map { |line| line.split("\"")[1] }
end

def external?(spec: String) -> Bool = spec.start_with?("std/") or spec.start_with?("pkg/")

def resolve(dir: String, spec: String) -> String
  parts: List[String] = dir.split("/")
  for part in spec.split("/")
    if part == ".."
      parts = parts.take(parts.size - 1)
    else
      parts = parts.push(part)
    end
  end

  parts.join("/")
end

# The module that an import of `file` reaches, as a path under src/ without the extension: `core/log`.
def target(file: String, spec: String) -> String
  parts = file.split("/")
  path = resolve(parts.take(parts.size - 1).join("/"), spec)
  return path if not path.start_with?("#{SRC}/")

  path.split("/").drop(1).join("/")
end

# A name that ends with a slash is a folder, any other is a module.
def allowed?(unit: String, names: List[String]) -> Bool
  names.any? { |name| unit == name or (name.end_with?("/") and unit.start_with?(name)) }
end

def imports(file: String) -> Result[List[String]] = ok(import_specs(try File.read_text(file)))

def reaches?(file: String, spec: String, names: List[String], externals: List[String], any_external: Bool) -> Bool
  return not any_external and not externals.include?(spec) if external?(spec)

  not allowed?(target(file, spec), names)
end

# The imports of `files` that reach a module outside `names`, or an external module that is not in `externals`
# (unless `any_external`).
def breaches(
  files: List[String],
  names: List[String],
  externals: List[String],
  any_external: Bool,
) -> Result[List[String]]
  found: List[String] = []
  for file in files
    for spec in try imports(file)
      if reaches?(file, spec, names, externals, any_external)
        found = found.push("#{file} imports #{spec}")
      end
    end
  end

  ok(found)
end

# The uses of IMPURE in the code (not the comments) of `files`.
def impure_uses(files: List[String]) -> Result[List[String]]
  found: List[String] = []
  for file in files
    for line in (try File.read_text(file)).split("\n")
      next if line.strip.start_with?("#")

      for word in IMPURE.select { |word| line.include?(word) }
        found = found.push("#{file} uses #{word}")
      end
    end
  end

  ok(found)
end

def names_of(files: List[String]) -> List[String] = files.map { |file| file.split("/").last.split(".")[0] }.sort

def folder(name: String) -> Result[List[String]] = agc_files("#{SRC}/#{name}")

def root_file(name: String) -> String = "#{SRC}/#{name}.agc"

# The files outside `home` and `except` that import a module of the folder `home`.
def importers(home: String, except: List[String]) -> Result[List[String]]
  found: List[String] = []
  for file in try agc_files(SRC)
    next if file.start_with?("#{SRC}/#{home}") or except.include?(file)

    if (try imports(file)).any? { |spec| not external?(spec) and allowed?(target(file, spec), [home]) }
      found = found.push(file)
    end
  end

  ok(found)
end

def test_the_core_is_pure_and_imports_only_itself_the_types_and_the_ports() -> Result[Void]
  Test.eq(try breaches(try folder("core"), ["core/", "types", "ports"], [], false), [])
end

def test_the_core_uses_no_task_channel_table_clock_file_entropy_or_actor() -> Result[Void]
  Test.eq(try impure_uses(try folder("core")), [])
end

def test_the_types_import_nothing_and_the_ports_only_the_types_and_the_log() -> Result[Void]
  try Test.eq(try breaches([root_file("types")], [], [], false), [])
  Test.eq(try breaches([root_file("ports")], ["types", "core/log"], [], false), [])
end

def test_an_adapter_imports_the_ports_the_types_and_the_log_and_only_net_the_wire_format() -> Result[Void]
  files = try folder("adapters")
  net = "#{SRC}/adapters/net.agc"
  try Test.eq(try breaches(files.select { |file| file != net }, ADAPTER_IMPORTS, [], true), [])
  Test.eq(try breaches([net], ADAPTER_IMPORTS + ["core/rpc"], [], true), [])
end

def test_the_record_format_is_pure_and_imports_only_the_types_and_the_binary_module() -> Result[Void]
  record = "#{SRC}/adapters/record.agc"
  try Test.eq(try impure_uses([record]), [])
  Test.eq(try breaches([record], ["types"], ["std/binary"], false), [])
end

def test_the_conformance_suite_imports_only_the_ports_the_types_and_the_log() -> Result[Void]
  Test.eq(try breaches([root_file("conformance")], ["ports", "types", "core/log"], [], false), [])
end

def test_the_shell_imports_the_core_the_ports_and_the_types_never_an_adapter() -> Result[Void]
  names = ["shell/", "core/", "ports", "types"]
  Test.eq(try breaches(try folder("shell"), names, [], true), [])
end

def test_only_the_api_imports_the_shell() -> Result[Void] = Test.eq(try importers("shell/", [root_file("raft")]), [])

def test_the_api_imports_the_shell_the_ports_the_types_and_the_ticks() -> Result[Void]
  names = ["shell/", "ports", "types", "adapters/ticks"]
  Test.eq(try breaches([root_file("raft")], names, [], false), [])
end

def test_a_public_path_of_an_adapter_imports_only_that_adapter() -> Result[Void]
  for name in PUBLIC_PATHS
    try Test.eq(try breaches([root_file(name)], ["adapters/#{name}"], [], false), [])
  end

  ok()
end

def test_the_layers_are_there_to_be_checked() -> Result[Void]
  at_root = (try agc_files(SRC)).select { |file| file.split("/").size == 2 }.sort
  try Test.eq(at_root, ROOT_FILES.map { |name| root_file(name) }.sort)
  try Test.eq(names_of(try folder("core")), CORE_FILES)
  try Test.eq(names_of(try folder("shell")), SHELL_FILES)
  Test.eq(names_of(try folder("adapters")), ADAPTER_FILES)
end
