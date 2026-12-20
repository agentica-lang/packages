import Fetch from "../src/fetch"
import Project from "../src/project"
import Skills from "../src/skills"

def test_description_forms() -> Result[Void]
  cases = [
    ["---\ndescription: Plain text\n---\n# Body\n", "Plain text"],
    ["---\r\ndescription: CRLF text\r\n---\r\n# Body\r\n", "CRLF text"],
    ["---\ndescription: one\n  two\nname: x\n---\n", "one two"],
    ["---\ndescription:\n  one\n  two\n---\n", "one two"],
    ["---\ndescription: >+\n  one\n\n  two\n---\n", "one two"],
    ["---\ndescription: |-\n  one\n  two\n---\n", "one two"],
    ["---\ndescription: \"one\n  two\"\n---\n", "one two"],
    ["---\ndescription: 'one two'\n---\n", "one two"],
    ["# No front matter\n", ""],
    ["---\nname: only-name\n---\n", ""],
  ]

  for pair in cases
    try Test.eq(Skills.description(pair[0]), pair[1])
  end

  ok()
end

def test_safe_file_checks() -> Result[Void]
  for good in ["SKILL.md", "references/api.md", "a/b/c.MD"]
    try Test.eq(Skills.safe_file?(good), true)
  end

  for bad in [
    "", "/etc/passwd", "../x.md", "./x.md", ".hidden.md", "a/.b.md", "a\\b.md", "C:x.md", "a//b.md", "a\nb.md",
  ]
    try Test.eq(Skills.safe_file?(bad), false)
  end

  ok()
end

def test_printable_escapes_controls() -> Result[Void]
  raw = "ok\tline\nA\rB#{String.from_code(27)}[31m#{String.from_code(127)}#{String.from_code(133)}"
  expected = "ok\tline\nA\\u000DB\\u001B[31m\\u007F\\u0085"
  Test.eq(Skills.printable(raw), expected)
end

def test_validate_git_entry() -> Result[Void]
  valid_commit = "0123456789abcdef0123456789abcdef01234567"
  good = Project.Entry(
    name: "db",
    git: "https://example.invalid/owner/repo",
    subdir: "sub/pkg",
    tag: "db-1.0.0",
    commit: valid_commit,
    path: "",
    workspace: false,
  )

  try Test.ok?(Fetch.validate_entry(good))
  try Test.ok?(Fetch.validate_entry(good.with(git: "file:///repos/demo.git", tag: "")))
  try Test.error?(Fetch.validate_entry(good.with(git: "--upload-pack=sh")))
  try Test.error?(Fetch.validate_entry(good.with(git: "ext::sh -c true")))
  try Test.error?(Fetch.validate_entry(good.with(tag: "-bad")))
  try Test.error?(Fetch.validate_entry(good.with(tag: ".bad")))
  try Test.error?(Fetch.validate_entry(good.with(tag: "a/b")))
  try Test.error?(Fetch.validate_entry(good.with(commit: "not-hex")))
  try Test.error?(Fetch.validate_entry(good.with(commit: "0123456789ABCDEF0123456789abcdef01234567")))
  try Test.error?(Fetch.validate_entry(good.with(subdir: "../escape")))
  Test.error?(Fetch.validate_entry(good.with(subdir: "a@b")))
end

def test_plan_tree_filters_and_enforces_limits() -> Result[Void]
  nul = String.from_code(0)
  oid = "0123456789abcdef0123456789abcdef01234567"
  good_listing = (
    "100644 blob #{oid}      12\tskills/demo/SKILL.md#{nul}" +
    "100644 blob #{oid}      10\tskills/demo/run.sh#{nul}" +
    "100644 blob #{oid}      10\tskills/demo/.hidden.md#{nul}" +
    "100644 blob #{oid}      20\tskills/demo/ref.MD#{nul}"
  )

  blobs = try Fetch.plan_tree(good_listing)
  try Test.eq(blobs.size, 2)
  try Test.eq(blobs[0].path, "skills/demo/SKILL.md")
  try Test.eq(blobs[1].path, "skills/demo/ref.MD")

  # Symlink and submodule under skills/ are errors.
  try Test.error?(Fetch.plan_tree("120000 blob #{oid}       5\tskills/demo/link.md#{nul}"))
  try Test.error?(Fetch.plan_tree("160000 commit #{oid}       -\tskills/demo/sub#{nul}"))
  try Test.error?(Fetch.plan_tree("120000 blob #{oid}       5\tskills#{nul}"))

  # Over 1 MiB per file is an error.
  try Test.error?(Fetch.plan_tree("100644 blob #{oid} 1048577\tskills/demo/big.md#{nul}"))

  # Over 16 MiB total is an error.
  many: List[String] = []
  for idx in 0...17
    many = many.push("100644 blob #{oid} 1048576\tskills/demo/f#{idx}.md")
  end

  try Test.error?(Fetch.plan_tree(many.join(nul)))

  # Case-insensitive collision is an error.
  collision = "100644 blob #{oid}      10\tskills/demo/a.md#{nul}100644 blob #{oid}      10\tskills/demo/A.md#{nul}"
  Test.error?(Fetch.plan_tree(collision))
end

def test_parse_manifest_and_lock() -> Result[Void]
  manifest = (
    "name = \"app\"\n\n[dependencies]\ndb = { git = \"https://example.invalid/o/r\", tag = \"v1\" }\nt = { git = \"https://example.invalid/o/t\", tag = \"t1\", group = \"test\" }\nws = { git = \"https://example.invalid/o/w\", tag = \"w1\", workspace = true }\n"
  )

  direct = try Project.parse_manifest_deps(manifest)
  try Test.eq(direct.size, 3)

  lock = (
    "version = 1\n\n[[package]]\nname = \"trans\"\ngit = \"https://example.invalid/o/x\"\ntag = \"v1\"\ncommit = \"0123456789abcdef0123456789abcdef01234567\"\n\n[[package]]\nname = \"ws\"\ngit = \"https://example.invalid/o/w\"\ntag = \"w1\"\ncommit = \"0123456789abcdef0123456789abcdef01234567\"\nrepository = \"https://example.invalid/o/w\"\n\n[[package]]\nname = \"ws/core\"\ngit = \"https://example.invalid/o/w\"\nsubdir = \"core\"\ntag = \"w1\"\ncommit = \"0123456789abcdef0123456789abcdef01234567\"\n\n[[package]]\nname = \"db\"\ngit = \"https://example.invalid/o/r\"\ntag = \"v1\"\ncommit = \"0123456789abcdef0123456789abcdef01234567\"\n\n[[package]]\nname = \"t\"\ngit = \"https://example.invalid/o/t\"\ntag = \"t1\"\ncommit = \"0123456789abcdef0123456789abcdef01234567\"\n"
  )

  entries = try Project.parse_lock(lock, direct)
  names = entries.map do |entry| entry.name end
  try Test.eq(names, ["db", "t", "ws/core"])
  try Test.error?(Project.parse_lock("version = 2\n", direct))

  missing = Project.parse_lock("version = 1\n", direct)
  try Test.error?(missing)
  Test.assert(missing.message.include?("agentica update"), "got #{missing.message}")
end
