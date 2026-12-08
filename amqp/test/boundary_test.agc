# The pure contexts (protocol/, connection/, channels/) do no I/O, start no task and read no clock: they never import
# session/ or `std/actor` and never use the modules that reach the machine. The time is an argument, and what the
# session must do comes back as data.
private

CONTEXTS = ["protocol", "connection", "channels"]
WORD_CHARS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"
MACHINE = ["TCP", "TLS", "Time", "Task", "File", "Dir", "Path", "Process", "System", "Random", "IO"]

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

# What a source breaks, one text for each line.
def violations(text: String) -> List[String]
  found: List[String] = []
  for line in code_lines(text)
    if line.start_with?("import ") and (line.include?("session/") or line.include?("std/actor"))
      found = found.push(line.strip)
    end

    for name in MACHINE
      if uses?(line, name)
        found = found.push(line.strip)
      end
    end
  end

  found
end

def test_the_detector_finds_what_the_pure_contexts_must_not_do() -> Result[Void]
  bad = [
    "import Session from \"../session/session\"",
    "import Actor from \"std/actor\"",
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
