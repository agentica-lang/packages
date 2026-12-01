## A client of one MCP server, on stdio or streamable HTTP: an actor that owns the server process or the HTTP session
## and sends one request at a time.
##
## The process starts on the first use, in its own process group, so a stop ends the programs it started too. When it
## exits, answers nothing in time or writes a line that is too long, the request fails with `mcp.unavailable` and the
## process is stopped; the next use starts it again. A request that times out or that the caller cancels is cancelled
## on the server with `notifications/cancelled`. Over HTTP the session is so ended (a DELETE) and started again,
## and a session that the server ended is started again at once, for the same request.

import Actor from "std/actor"
import Http from "http"
import JsonRpc from "jsonrpc"
import Lifecycle from "lifecycle"
import Notices from "notices"
import Tools from "tools"
import {Id, Message} from "jsonrpc"

UNAVAILABLE = "mcp.unavailable"
CANCELLED = Notices.CANCELLED_KIND
## How many notices wait to be read before newer ones are dropped.
MAX_NOTICES = 64
CALL_MARGIN_MS = 5000
## How often a request in flight looks whether the caller cancelled it.
SLICE_MS = 50
## The most pages of `tools/list` read; a cursor seen before ends the list too.
MAX_PAGES = 100

## How to start a server: a `command` on stdio, or a `url` on streamable HTTP.
struct Server
  name: String
  command: String = ""
  args: List[String] = []
  ## Variables added to the environment the server inherits.
  env: Map[String, String] = {}
  ## The file that gets the server's stderr; `""` leaves it on ours.
  log: String = ""
  ## The folder the server starts in; `.` is ours.
  cwd: String = "."
  url: String = ""
  ## Headers sent with each HTTP request; their values never show in an error.
  headers: Map[String, String] = {}
end

struct Options
  ## The name the client gives the server in `initialize`.
  client_name: String = "agentica-mcp"
  ## The longest wait for the start and the `initialize` answer.
  start_ms: Int = 30_000
  ## The longest wait for the answer to one request (all the pages of `tools/list` share it); the start has its own.
  timeout_ms: Int = 60_000
  ## The largest JSON answer or SSE event over HTTP.
  max_message_bytes: Int = 4_194_304
end

struct Client
  server: Server
  options: Options
  actor: Actor.Ref[State, Msg]
  ## The progress and log lines of the requests, and the lists that changed, as the server tells them.
  notices: Channel[Notices.Notice]
end

## Starts the client; the server process starts on the first use.
def start(server: Server, version: String, options: Options = Options()) -> Client
  notices: Channel[Notices.Notice] = Channel.new(MAX_NOTICES)
  watch = Notices.Watch(notices: notices)
  init = -> { State(server: server, options: options, version: version, watch: watch) }
  actor = Actor.start(Actor.Behaviour(init: init, handle: &handle, terminate: some(&terminate)))
  Client(server: server, options: options, actor: actor, notices: notices)
end

def tools(client: Client) -> Result[List[Tools.Tool]]
  flat(Actor.call(client.actor.address, wait_ms(client)) do |reply| Msg.Tools(reply) end)
end

def call(
  client: Client,
  name: String,
  arguments: JSON.Value,
  canceller: Optional[Notices.Canceller] = none,
) -> Result[Tools.Output]
  flat(
    Actor.call(client.actor.address, wait_ms(client)) do |reply|
      Msg.Call(CallJob(name: name, arguments: arguments, canceller: canceller, reply: reply))
    end,
  )
end

## Stops the client and its server process.
def stop(client: Client) -> Void
  _ = Actor.stop(client.actor, CALL_MARGIN_MS)
  client.notices.close
end

private

struct State
  server: Server
  options: Options
  version: String
  process: Optional[Process] = none
  link: Optional[Http.Link] = none
  next_id: Int = 1
  # Where the notices of the request in flight go, and what cancels it.
  watch: Notices.Watch
  # The task that reads the GET stream of the HTTP session, for the lists that changed.
  listener: Optional[Task[Result[Void]]] = none
end

struct CallJob
  name: String
  arguments: JSON.Value
  canceller: Optional[Notices.Canceller]
  reply: Channel[Result[Tools.Output]]
end

enum Msg
  Tools(Channel[Result[List[Tools.Tool]]])
  Call(CallJob)
end

struct Done[T]
  state: State
  result: Result[T]
end

def wait_ms(client: Client) -> Int = client.options.start_ms + client.options.timeout_ms + CALL_MARGIN_MS

def flat[T](result: Result[Result[T]]) -> Result[T]
  case result
    ok(inner) -> inner
    error(e) -> error("mcp: #{e.message}", kind: UNAVAILABLE, cause: e)
  end
end

def handle(state: State, msg: Msg) -> Actor.Step[State]
  case msg
    Msg.Tools(reply) ->
      done = list_tools(state.with(watch: Notices.Watch(notices: state.watch.notices)))
      _ = Actor.reply(reply, done.result)
      Actor.continue(done.state)
    Msg.Call(job) ->
      watch = Notices.Watch(notices: state.watch.notices, canceller: job.canceller)
      done = call_tool(state.with(watch: watch), job.name, job.arguments)
      _ = Actor.reply(job.reply, done.result)
      Actor.continue(done.state)
  end
end

def terminate(state: State) -> Void
  _ = closed(state)
  state.watch.notices.close
end

def closed(state: State) -> State
  for process in option_list(state.process)
    Process.close(process)
  end

  for link in option_list(state.link)
    Http.close(link)
  end

  quiet(state).with(process: none, link: none)
end

def quiet(state: State) -> State
  for listener in option_list(state.listener)
    Task.cancel(listener)
    _ = Task.await(listener)
  end

  state.with(listener: none)
end

def list_tools(state: State) -> Done[List[Tools.Tool]]
  case started(state)
    error(e) -> Done(state: closed(state), result: error(e))
    ok(ready) -> pages(ready, deadline_after_start(ready))
  end
end

def pages(state: State, deadline: Int) -> Done[List[Tools.Tool]]
  tools: List[Tools.Tool] = []
  cursor = ""
  seen: Set[String] = Set.new([])
  current = state
  for _page in 1..MAX_PAGES
    done = request(current, "tools/list", Tools.list_params(cursor), some(deadline))
    current = done.state
    case done.result
      ok(result) ->
        page = Tools.page(result)
        tools = tools + page.tools
        seen = seen.add(cursor)
        cursor = page.cursor
        return Done(state: current, result: ok(tools)) if cursor.empty? or seen.include?(cursor)
      error(e) -> return Done(state: current, result: error(e))
    end
  end

  Done(state: current, result: ok(tools))
end

def call_tool(state: State, name: String, arguments: JSON.Value) -> Done[Tools.Output]
  if Notices.cancelled?(state.watch)
    return Done(state: state, result: error("mcp: tools/call was cancelled", kind: CANCELLED))
  end

  done = request(state, "tools/call", Tools.call_params(name, arguments), none, true)
  case done.result
    ok(result) -> Done(state: done.state, result: ok(Tools.output(result)))
    error(e) -> Done(state: done.state, result: error(e))
  end
end

# A request: the server starts first, then the request has `deadline` (or `timeout_ms` from now). A failure that leaves
# the server in doubt stops it; a session that the server ended starts again once, inside the same deadline.
def request(
  state: State,
  method: String,
  params: JSON.Value,
  deadline: Optional[Int],
  progress: Bool = false,
) -> Done[JSON.Value]
  case started(state)
    error(e) -> Done(state: closed(state), result: error(e))
    ok(ready) ->
      due = deadline.unwrap_or(deadline_after_start(ready))
      done = attempt(ready, method, params, due, progress)
      case done.result
        error(e) if e.kind == Http.EXPIRED ->
          again = attempt(done.state, method, params, due, progress)
          case again.result
            error(e2) if e2.kind == Http.EXPIRED ->
              Done(state: again.state, result: error(e2.message, kind: UNAVAILABLE))
            _ -> again
          end

        _ -> done
      end
  end
end

# A start failure (the reopen) returns before a request is sent, so it cannot trigger another retry.
def attempt(state: State, method: String, params: JSON.Value, due: Int, progress: Bool) -> Done[JSON.Value]
  case started(state, some(due))
    ok(ready) ->
      id = ready.next_id
      next = ready.with(next_id: id + 1)
      sent = params
      if progress
        sent = Notices.with_token(params, id)
      end

      if Notices.cancelled?(next.watch)
        return Done(state: ready, result: error("mcp: #{method} was cancelled", kind: CANCELLED))
      end

      result = send(next, id, method, sent, due)
      case result
        error(e) if e.kind == UNAVAILABLE -> Done(state: closed(next), result: result)
        error(e) if e.kind == Http.EXPIRED -> Done(state: next.with(link: none), result: result)
        _ -> Done(state: next, result: result)
      end

    error(e) -> Done(state: closed(state), result: error(e))
  end
end

def deadline_after_start(state: State) -> Int = Time.monotonic_ms() + state.options.timeout_ms

def send(state: State, id: Int, method: String, params: JSON.Value, deadline: Int) -> Result[JSON.Value]
  case state.link
    some(link) -> Http.exchange(link, state.watch, id, method, params, deadline)
    none -> exchange(state.process.unwrap!, state.watch, id, method, params, deadline)
  end
end

def started(state: State, request_deadline: Optional[Int] = none) -> Result[State]
  return ok(state) if state.process.some? or state.link.some?
  return connected(state, request_deadline) if not state.server.url.empty?

  server = state.server
  spawned = Process.spawn(
    server.command,
    server.args,
    Process.Options(env: server.env, err: server.log, pgroup: true, chdir: server.cwd),
  )

  process = try unavailable(server, spawned)
  ready = state.with(process: some(process))
  deadline = Time.monotonic_ms() + state.options.start_ms
  quiet_watch = Notices.Watch(notices: state.watch.notices)
  case greeted(process, quiet_watch, ready.next_id, hello(state), deadline)
    ok(_) -> ok(ready.with(next_id: ready.next_id + 1))
    error(e) ->
      Process.close(process)
      error(e)
  end
end

def hello(state: State) -> JSON.Value
  client = Lifecycle.Implementation(name: state.options.client_name, version: state.version)
  Lifecycle.hello_json(Lifecycle.Hello(capabilities: JSON.object({}), client: client))
end

def greeted(process: Process, watch: Notices.Watch, id: Int, params: JSON.Value, deadline: Int) -> Result[Void]
  # A server that refuses `initialize` is unavailable, as over HTTP, not a refused call.
  result = try as_unavailable(exchange(process, watch, id, Lifecycle.INITIALIZE, params, deadline))
  _ = try as_unavailable(Lifecycle.read_welcome(result))
  initialized = line(JsonRpc.notification(Lifecycle.INITIALIZED))
  down(Process.send(process, initialized, wait(deadline)), Lifecycle.INITIALIZED)
end

def connected(state: State, request_deadline: Optional[Int]) -> Result[State]
  server = state.server
  start_deadline = Time.monotonic_ms() + state.options.start_ms
  # A reopen gets at most the time left on its request.
  deadline = [start_deadline, request_deadline.unwrap_or(start_deadline)].min.unwrap!
  opened = Http.open(
    server.url,
    server.headers,
    state.options.max_message_bytes,
    state.next_id,
    hello(state),
    deadline,
  )

  link = try unavailable(server, opened)
  ready = quiet(state).with(link: some(link), next_id: state.next_id + 1)
  return ok(ready) if not link.changes

  watch = Notices.Watch(notices: state.watch.notices)
  ok(ready.with(listener: some(Task.spawn do Http.listen(link, watch) end)))
end

# Sends the request and reads lines up to its answer: a request of the server gets its answer on the way, a
# notification is passed on as a notice, and a line that is no JSON is skipped. A request that times out or is
# cancelled is cancelled on the server.
def exchange(
  process: Process,
  watch: Notices.Watch,
  id: Int,
  method: String,
  params: JSON.Value,
  deadline: Int,
) -> Result[JSON.Value]
  try down(Process.send(process, line(JsonRpc.request(id, method, params)), wait(deadline)), method)
  while true
    left = deadline - Time.monotonic_ms()
    if left <= 0
      # `initialize` is never cancelled.
      if method != Lifecycle.INITIALIZE
        _ = Process.send(process, line(Notices.cancelled(id, "timed out")), SLICE_MS)
      end

      return error("mcp: no answer to #{method} in time", kind: UNAVAILABLE)
    end

    if Notices.cancelled?(watch)
      try down(Process.send(process, line(Notices.cancelled(id, "cancelled by the caller")), wait(deadline)), method)
      return error("mcp: #{method} was cancelled", kind: CANCELLED)
    end

    polled = Process.poll_line(process, [left, SLICE_MS].min.unwrap!)
    next if timed_out?(polled)

    text = try down(polled, method)
    case JsonRpc.decode(text)
      ok(Message.Response(answer)) if answer.id == some(Id.Number(id)) -> return JsonRpc.outcome(answer)
      ok(Message.Request(call)) ->
        try down(Process.send(process, line(Lifecycle.answer(call)), wait(deadline)), method)
      ok(Message.Notification(note)) -> Notices.tell(watch, note, id)
      error(e) if JsonRpc.claims?(text, id) ->
        return error("mcp: a bad answer to #{method}: #{e.message}", kind: UNAVAILABLE, cause: e)
      _ -> nil
    end
  end

  error("mcp: not reached", kind: UNAVAILABLE)
end

def timed_out?(polled: Result[String]) -> Bool
  case polled
    error(e) -> e.kind == "process.timeout"
    ok(_) -> false
  end
end

def wait(deadline: Int) -> Int = [deadline - Time.monotonic_ms(), 1].max.unwrap!

def down[T](result: Result[T], method: String) -> Result[T]
  case result
    ok(value) -> ok(value)
    error(e) -> error("mcp: the server stopped answering (#{method}): #{e.message}", kind: UNAVAILABLE, cause: e)
  end
end

def line(message: Message) -> String = "#{JsonRpc.encode(message)}\n"

def as_unavailable[T](result: Result[T]) -> Result[T]
  case result
    ok(value) -> ok(value)
    error(e) -> error(e.message, kind: UNAVAILABLE, cause: e)
  end
end

def unavailable[T](server: Server, result: Result[T]) -> Result[T]
  case result
    ok(value) -> ok(value)
    error(e) -> error("mcp: cannot start #{server.name}: #{e.message}", kind: UNAVAILABLE, cause: e)
  end
end

def option_list[T](value: Optional[T]) -> List[T]
  case value
    some(x) -> [x]
    none -> []
  end
end
