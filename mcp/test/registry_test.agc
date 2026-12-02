import HttpServer from "../src/http_server"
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

def test_bad_uri_templates_are_refused() -> Result[Void]
  for template in ["x://{a", "x://{}", "x://{a}{b}", "x://{+a}", "x://{a}/{a}", "x://a}", "x://{a}}"]
    try Test.eq([template, kind_of(Registry.check(with_template(template)))], [template, Registry.INVALID])
  end

  Test.eq(Registry.check(with_template("x://{a}/{b_2}.txt")).ok?, true)
end

def test_template_parts_are_decoded_and_never_leave_their_segment() -> Result[Void]
  try Test.eq(Registry.matched("x://{a}.txt", "x://%41b.txt").unwrap!, {"a": "Ab"})
  for uri in [
    "x://%2F.txt", "x://...txt", "x://%2E%2E.txt", "x://a?b.txt", "x://%zz.txt", "x://..%5C..%5Cetc.txt",
    "x://%00.txt", "x://%0A.txt", "x://%7F.txt", "x://%C2%85.txt", "x://%E2%80%A8.txt",
  ]
    try Test.eq([uri, Registry.matched("x://{a}.txt", uri).some?.to_s], [uri, "false"])
  end

  ok()
end

def test_http_options_that_cannot_be_served_are_refused() -> Result[Void]
  registry = Registry.registry("s", "1")
  bad = [
    HttpServer.HttpOptions(max_sessions: 0),
    HttpServer.HttpOptions(max_sessions_per_identity: 0),
    HttpServer.HttpOptions(idle_ms: 0),
  ]

  for options in bad
    try Test.eq(kind_of(HttpServer.http_app(registry, options)), HttpServer.OPTIONS)
  end

  try Test.eq(HttpServer.http_app(registry).ok?, true)
  live = try Registry.live(registry)
  refused = kind_of(HttpServer.http_app(live, HttpServer.HttpOptions(sessions: some(false))))
  served = HttpServer.http_app(live).ok?
  Registry.close(live)
  try Test.eq([refused, served.to_s], [HttpServer.OPTIONS, "true"])
  Test.eq(HttpServer.http_app(registry, HttpServer.HttpOptions(sessions: some(false))).ok?, true)
end

def test_a_live_registry_refuses_an_edit_that_cannot_be_served() -> Result[Void]
  try Test.eq(kind_of(Registry.change(Registry.registry("s", "1"), ->(r: Registry.Registry) { r })), Registry.INVALID)
  live = try Registry.live(with_tools(["a"]))
  twice = ->(r: Registry.Registry) { r.with(tools: r.tools + r.tools) }
  try Test.eq(kind_of(Registry.change(live, twice)), Registry.INVALID)
  try Test.eq(Registry.current(live).tools.size, 1)
  try Test.eq(Registry.last_change(live), 0)
  try Registry.change(live, ->(r: Registry.Registry) { r.with(tools: []) })
  try Test.eq(Registry.changes(live, 0).map { |c| c.method }, ["notifications/tools/list_changed"])
  crash = ->(r: Registry.Registry) { r.with(tools: [r.tools[5]]) }
  try Test.eq(kind_of(Registry.change(live, crash)), Registry.INVALID)
  try Test.eq(Registry.current(live).tools.size, 0)
  Registry.close(live)
  Test.eq(kind_of(Registry.change(live, ->(r: Registry.Registry) { r })), Registry.INVALID)
end

private

def test_changes_no_longer_kept_come_back_as_a_change_of_each_list() -> Result[Void]
  live = try Registry.live(with_tools(["a"]))
  read = ->(_uri: String) { ok(Registry.Body.Text("")) }
  try Registry.change(
    live,
    ->(r: Registry.Registry) { Registry.resource(r, Registry.Resource(uri: "n://a", name: "a", read: read)) },
  )

  toggles = [with_tools([]).tools, with_tools(["a"]).tools]
  for i in 1..120
    try Registry.change(live, ->(r: Registry.Registry) { r.with(tools: toggles[i % 2]) })
  end

  from_start = Registry.changes(live, 0)
  try Test.eq(
    from_start.take(4).map { |c| "#{c.number} #{c.method}" },
    [
      "20 notifications/tools/list_changed",
      "20 notifications/resources/list_changed",
      "20 notifications/prompts/list_changed",
      "21 notifications/tools/list_changed",
    ],
  )

  try Test.eq([from_start.size, Registry.changes(live, 30).size, Registry.changes(live, 30)[0].number], [103, 90, 31])
  Registry.close(live)
  ok()
end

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

def with_template(uri_template: String) -> Registry.Registry
  read = ->(_parts: Map[String, String]) { ok(Registry.Body.Text("")) }
  Registry.registry("s", "1")
    |> Registry.template(Registry.Template(uri_template: uri_template, name: "t", read: read))
end
