# The reader against expat: test/fixtures/xml_peer.py writes random documents, some of them broken, with the tree
# expat reads from each or null when it refuses one. `Xml.parse` must accept the same documents and read the same
# trees, with a DOCTYPE skipped, and the writer must write each tree so that it reads back the same.

import Xml from "../src/xml"

private

PEER = "test/fixtures/xml_peer.py"
PEER_MS = 60_000
OPTIONS = Xml.ParseOptions(allow_doctype: true)
# Documents per test: a test has a budget of steps, so the seeds are spread over tests.
COUNT = 50

# A document, and the tree expat read from it, or none when expat refused it.
struct Case
  doc: String
  tree: Optional[JSON.Value]
end

def peer(seed: Int) -> Result[List[Case]]
  process = try Process.spawn_captured(
    "python3",
    ["-I", PEER, "#{seed}", "#{COUNT}"],
    Process.Options(timeout_ms: PEER_MS),
  )

  output = try Process.output(process, PEER_MS)
  _ = Process.wait(process, PEER_MS)
  cases: List[Case] = []
  for line in output.stdout.split("\n")
    next if line.empty?

    parsed = try JSON.parse(line)
    tree = try parsed.get("tree")
    found: Optional[JSON.Value] = none
    if tree.list.ok?
      found = some(tree)
    end

    cases = cases.push(Case(doc: try (try parsed.get("doc")).string, tree: found))
  end

  ok(cases)
end

# A tree of the peer: [name, [[attribute, value], ...], [child, ...]], a child a text or such a list.
def element_of(json: JSON.Value) -> Result[Xml.Element]
  parts = try json.list
  attributes: List[Xml.Attr] = []
  for pair in try parts[1].list
    both = try pair.list
    attributes = attributes.push(Xml.attr(try both[0].string, try both[1].string))
  end

  children: List[Xml.Node] = []
  for child in try parts[2].list
    case child.string
      ok(text) -> children = children.push(Xml.text(text))
      error(_) -> children = children.push(Xml.Node.Element(try element_of(child)))
    end
  end

  ok(Xml.Element(name: try parts[0].string, attributes: attributes, children: children))
end

def agrees(item: Case) -> Result[Void]
  read = Xml.parse(item.doc, OPTIONS)
  case item.tree
    none ->
      return error("expat refuses #{item.doc.inspect}, parse reads it") if read.ok?

      ok()
    some(json) ->
      wanted = try element_of(json)
      case read
        ok(document) ->
          try Test.eq(document.root, wanted)
          written = try Xml.to_s(document.root)
          again = try Xml.parse(written, OPTIONS)
          Test.eq(again.root, document.root)
        error(e) -> error("expat reads #{item.doc.inspect}, parse gives #{e.kind}: #{e.message}")
      end
  end
end

# The generator gives most documents whole and some broken: both sides of the comparison are exercised.
def agrees_on(seed: Int) -> Result[Void]
  accepted = 0
  for item in try peer(seed)
    try agrees(item)
    if item.tree.some?
      accepted += 1
    end
  end

  Test.eq(accepted > COUNT / 3 and accepted < COUNT, true)
end

def test_the_reader_agrees_with_expat_on_seed_1() -> Result[Void] = agrees_on(1)

def test_the_reader_agrees_with_expat_on_seed_2() -> Result[Void] = agrees_on(2)

def test_the_reader_agrees_with_expat_on_seed_3() -> Result[Void] = agrees_on(3)

def test_the_reader_agrees_with_expat_on_seed_4() -> Result[Void] = agrees_on(4)

def test_the_reader_agrees_with_expat_on_seed_5() -> Result[Void] = agrees_on(5)

def test_the_reader_agrees_with_expat_on_seed_6() -> Result[Void] = agrees_on(6)

def test_the_reader_agrees_with_expat_on_seed_7() -> Result[Void] = agrees_on(7)

def test_the_reader_agrees_with_expat_on_seed_8() -> Result[Void] = agrees_on(8)
