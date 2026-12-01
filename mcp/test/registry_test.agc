import Registry from "../src/registry"

struct Nothing
end

def test_a_registry_with_good_names_can_be_served() -> Result[Void]
  registry = with_tools(["read_file", "db.query-2", "x" * Registry.MAX_NAME])
  Test.eq(Registry.check(registry).ok?, true)
end

def test_bad_names_and_names_twice_are_refused() -> Result[Void]
  for names in [[""], ["has space"], ["slash/name"], ["x" * (Registry.MAX_NAME + 1)], ["echo", "echo"]]
    try Test.eq([names.join(",")] + [kind_of(Registry.check(with_tools(names)))], [names.join(","), Registry.INVALID])
  end

  read = ->(_uri: String) { ok(Registry.Body.Text("")) }
  twice = Registry.Resource(uri: "note://a", name: "a", read: read)
  resources = Registry.registry("s", "1")
    |> Registry.resource(twice)
    |> Registry.resource(twice)

  try Test.eq(kind_of(Registry.check(resources)), Registry.INVALID)
  Test.eq(kind_of(Registry.check(Registry.registry("s", "1").with(page_size: 0))), Registry.INVALID)
end

private

def with_tools(names: List[String]) -> Registry.Registry
  registry = Registry.registry("s", "1")
  for name in names
    registry = Registry.tool(registry, name, "", JSON.schema(Nothing), Nothing.codec, &nothing)
  end

  registry
end

def nothing(_args: Nothing) -> Result[Registry.ToolResult] = ok(Registry.text(""))

def kind_of[T](result: Result[T]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> e.kind
  end
end
