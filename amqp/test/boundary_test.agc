# The pure contexts (protocol/, connection/, channels/) do no I/O, start no task and read no clock. This test checks
# their sources: no import of session/, no import of a `std/` module that is not in the short list of the pure
# ones, and
# no line that names a module that reaches the machine. The time is an argument, and what the session must do
# comes back
# as data.
private

CONTEXTS = ["protocol", "connection", "channels"]
WORD_CHARS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"
PURE_STD = ["std/binary", "std/uri"]
MACHINE = [
  "TCP",
  "TLS",
  "HttpWire",
  "Time",
  "Task",
  "Channel",
  "File",
  "Dir",
  "Process",
  "System",
  "Random",
  "IO",
  "Profile",
  "LogRegistry",
]

def code_lines(text: String) -> List[String] = text.split("\n").select { |line| not line.strip.start_with?("#") }

def word_char?(c: String) -> Bool = WORD_CHARS.include?(c)

# The module is used when its name and a dot follow a character that is not part of a longer name (`Time.now`, not
# `Runtime.now`).
def uses?(line: String, name: String) -> Bool
  parts = line.split("#{name}.")
  index = 0
  while index < parts.size - 1
    before = parts[index]
    return true if before.empty? or not word_char?(before.chars.last)

    index += 1
  end

  false
end

# The import of the session, or of a `std/` module that is not a pure one.
def bad_import?(line: String) -> Bool
  parts = line.split("\"")
  return false if parts.size < 2

  path = parts[1]
  path.include?("session/") or (path.start_with?("std/") and not PURE_STD.include?(path))
end

# What a source breaks, one text for each line. A name inside a string literal counts too: a false positive, which
# is cheap to write another way.
def violations(text: String) -> List[String]
  found: List[String] = []
  for raw in code_lines(text)
    line = raw.strip
    if line.start_with?("import ") and bad_import?(line)
      found = found.push(line)
    end

    for name in MACHINE
      if uses?(line, name)
        found = found.push(line)
      end
    end
  end

  found
end

def test_the_detector_finds_what_the_pure_contexts_must_not_do() -> Result[Void]
  bad = [
    "import Session from \"../session/session\"",
    "import Actor from \"std/actor\"",
    "  import Json from \"std/json\"",
    "  import Local from \"../session/link\"",
    "x = HttpWire.read(socket)",
    "ch = Channel.new(1)",
    "now = Time.monotonic_ms()",
    "  socket = TCP.connect(host, port)",
    "task = Task.spawn(-> { 1 })",
  ]

  for line in bad
    try Test.eq(violations(line), [line.strip])
  end

  clean = [
    "# Time.now is read by the session",
    "runtime = Runtime.now()",
    "import Frames from \"../protocol/frames\"",
    "import Binary from \"std/binary\"",
    "  import URI from \"std/uri\"",
    "scope = Failure.Scope.Channel",
    "  deadline = now + timeout",
  ]

  Test.eq(violations(clean.join("\n")), [])
end

def test_no_file_of_the_pure_contexts_reaches_the_session_or_the_machine() -> Result[Void]
  checked = 0
  for context in CONTEXTS
    folder = "src/#{context}"
    for name in try Dir.list(folder)
      if name.end_with?(".agc")
        text = try File.read_text("#{folder}/#{name}")
        try Test.eq(violations(text).map { |line| "#{folder}/#{name}: #{line}" }, [])
        checked += 1
      end
    end
  end

  # A folder that moved or was renamed must not make the test check nothing.
  Test.eq(checked >= 8, true)
end
