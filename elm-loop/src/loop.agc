## The Elm loop for any UI: a model, messages, and effects as values. `update` and `view` are pure; `program` alone
## draws, reads events (a backend), keeps time and runs the commands. It is generic over the view `V` and the event
## `E`, and imports nothing: a terminal, a phone or a test gives it a backend.

## An effect for `program` to run.
enum Cmd[Msg]
  ## Calls the function in a task of its own and gives the message it returns to `update`.
  Run(Fn[Msg])
  ## Gives the backend's screen to another program while the function runs (`Backend.suspend`), then takes it again,
  ## and gives the message to `update`, after the events the backend gives back. The loop waits for the function: it
  ## updates and draws nothing meanwhile, and the next draw starts from nothing. `next_event` is still called: the
  ## events that wait when the function ends (the first 1,024) reach `update` before its message, and the rest after
  ## it. A backend with a `suspend` gives no event while its screen is away. A crash in the function ends the loop
  ## with an error once the screen is taken again. A backend with no `suspend` just waits for the function.
  Suspend(Fn[Msg])
  ## Ends the loop.
  Quit
end

## What `program` listens to while `subscriptions` gives it.
enum Sub[Msg, E]
  ## The message every so many milliseconds (10 or more; a shorter period counts as 10).
  Tick(Int, Msg)
  ## Each event of the backend as a message.
  Events(Fn[E, Msg])
end

## What `update` gives: the next model and the commands to run.
struct Step[M, Msg]
  model: M
  cmds: List[Cmd[Msg]] = []
end

## What `program` needs of a UI: `draw` shows a view, `next_event` waits for an event. `S` is what `draw` keeps
## between frames (the cells on the screen, for example); a UI with nothing to keep can use any type and give it back.
struct Backend[V, E, S]
  ## Shows the view. Gets what the last call gave, or none for the first frame and after a frame has to start from
  ## nothing (`invalidates`, `Cmd.Suspend`), and gives the state for the next frame.
  draw: Fn[V, Optional[S], Result[S]]
  ## Waits up to so many milliseconds for an event: none when none came, an error once the UI is gone. It is called
  ## in a task of its own, and must give back at least every 50 ms or so, as the loop only stops it between calls.
  next_event: Fn[Int, Result[Optional[E]]]
  ## True for an event that makes the last frame wrong (a resize): the next `draw` gets none.
  invalidates: Optional[Fn[E, Bool]] = none
  ## For `Cmd.Suspend`: gives the screen away, and gives the function that takes it again with the events that follow.
  suspend: Optional[Fn[Result[Fn[Result[List[E]]]]]] = none
end

## A program: the first model, how a message changes it, what it shows and what it listens to, and the commands to
## run at the start.
struct App[M, Msg, V, E]
  model: M
  update: Fn[M, Msg, Step[M, Msg]]
  view: Fn[M, V]
  subscriptions: Fn[M, List[Sub[Msg, E]]]
  cmds: List[Cmd[Msg]] = []
end

## Runs `app` on `backend` until a command is `Cmd.Quit`, and gives the last model. After the messages that came
## together it draws `view(model)`. Gives an error when the backend fails or `update`, `view`, `subscriptions` or a
## `Cmd.Run` function stops with a runtime error. An event that comes after the quit may be lost.
def program[M, Msg, V, E, S](backend: Backend[V, E, S], app: App[M, Msg, V, E]) -> Result[M]
  inbox: Channel[Input[Msg, E]] = Channel.new(INBOX)
  stop: Channel[Bool] = Channel.new(1)
  reader = Task.spawn do read_events(backend, inbox, stop) end
  # The loop runs in a task of its own so that a crash in the app's functions comes back as an error and the
  # reader still stops.
  result = Task.await(Task.spawn do loop(backend, app, inbox) end)
  # Not a cancel: the reader ends its wait and stops by itself, so that it takes no event after the loop.
  stop.close
  # A reader that waits to send into a full inbox ends at once, and a command that is still running has its message
  # dropped: its work is not cancelled.
  inbox.close
  Task.await(reader)
  result
end

private

# Messages that wait for `update` before senders wait.
INBOX = 1024
# How long a send waits for room before it checks again that the inbox is open.
SEND_MS = 100
# How long the reader waits for an event before it checks that the loop still runs.
READ_MS = 50
# The shortest tick period.
MIN_TICK_MS = 10
# How long to wait for input with no tick to keep.
IDLE_MS = 60_000

enum Input[Msg, E]
  Event(E)
  App(Msg)
  Failed(String)
end

def loop[M, Msg, V, E, S](
  backend: Backend[V, E, S],
  app: App[M, Msg, V, E],
  inbox: Channel[Input[Msg, E]],
) -> Result[M]
  step = Step(model: app.model, cmds: app.cmds)
  shown: Optional[S] = none
  # When each tick period is due next, by period.
  dues: Map[Int, Int] = {}
  # What a suspend gives back: it joins the inputs that wait, and never goes through the inbox, which only this task
  # takes from.
  carried: List[Input[Msg, E]] = []
  while true
    return ok(step.model) if step.cmds.any?(&quit?)

    start(step.cmds, inbox)
    for cmd in step.cmds
      case cmd
        Cmd.Suspend(work) ->
          back = try run_suspended(backend, work)
          carried = carried + back
          shown = none
        _ -> next
      end
    end

    drawn = try backend.draw.call(app.view.call(step.model), shown)
    shown = some(drawn)
    subs = app.subscriptions.call(step.model)
    dues = scheduled(subs, dues, Time.monotonic_ms())
    inputs = pending(inbox, dues, Time.monotonic_ms(), carried)
    carried = []
    for input in inputs
      case input
        Input.Failed(message) -> return error(message)
        Input.Event(event) if invalidates?(backend, event) -> shown = none
        _ -> next
      end
    end

    # The due ticks go with the inputs, and only they move on: a tick is never skipped while input comes.
    now = Time.monotonic_ms()
    msgs = inputs.flat_map { |input| messages(input, subs) } + subs.flat_map { |sub| tick_message(sub, dues, now) }
    step = updated(app.update, step.model, msgs)
    dues = advanced(dues, now)
  end

  ok(step.model)
end

def invalidates?[V, E, S](backend: Backend[V, E, S], event: E) -> Bool
  backend.invalidates.map { |check| check.call(event) }.unwrap_or(false)
end

def start[Msg, E](cmds: List[Cmd[Msg]], inbox: Channel[Input[Msg, E]]) -> Void
  for cmd in cmds
    case cmd
      Cmd.Run(work) -> Task.spawn do run_work(work, inbox) end
      Cmd.Suspend(_), Cmd.Quit -> next
    end
  end
end

# The screen is taken again whatever the work does. Gives the events the backend gives back, then the work's message.
def run_suspended[V, E, S, Msg](backend: Backend[V, E, S], work: Fn[Msg]) -> Result[List[Input[Msg, E]]]
  take_back = try given_away(backend)
  outcome = Task.await(Task.spawn do ok(work.call()) end)
  taken = take_back.call()
  case outcome
    ok(_) -> try taken
    error(e) ->
      case taken
        ok(_) -> return error(e.message)
        error(lost) -> return error("#{e.message}; then #{lost.message}")
      end
  end

  # The error case returned above.
  inputs: List[Input[Msg, E]] = taken.unwrap!.map { |event| Input.Event(event) }
  ok(inputs.push(Input.App(outcome.unwrap!)))
end

def given_away[V, E, S](backend: Backend[V, E, S]) -> Result[Fn[Result[List[E]]]]
  case backend.suspend
    some(suspend) -> suspend.call()
    none -> ok(-> { ok([]) })
  end
end

# The work runs in a task of its own so that a crash comes back as an error, not a crash of the loop.
def run_work[Msg, E](work: Fn[Msg], inbox: Channel[Input[Msg, E]]) -> Void
  input: Input[Msg, E] = case Task.await(Task.spawn do ok(work.call()) end)
    ok(msg) -> Input.App(msg)
    error(e) -> Input.Failed(e.message)
  end

  deliver(inbox, input)
end

# Puts the input in the inbox, waiting while the loop is busy and the inbox is full. It ends when the input is in or
# the inbox is closed (a send to a closed inbox fails at once, so it never spins); SEND_MS only sets how often
# it looks.
def deliver[Msg, E](inbox: Channel[Input[Msg, E]], input: Input[Msg, E]) -> Void
  while not inbox.closed?
    break if inbox.send(input, SEND_MS).ok?
  end
end

# A crash in `next_event` comes back as a failure of the loop, as the reader cannot tell it itself.
def read_events[V, E, S, Msg](backend: Backend[V, E, S], inbox: Channel[Input[Msg, E]], stop: Channel[Bool]) -> Void
  outcome = Task.await(Task.spawn do reading(backend, inbox, stop) end)
  return if outcome.ok?

  input: Input[Msg, E] = Input.Failed(outcome.message)
  deliver(inbox, input)
end

def reading[V, E, S, Msg](
  backend: Backend[V, E, S],
  inbox: Channel[Input[Msg, E]],
  stop: Channel[Bool],
) -> Result[Void]
  while not stop.closed?
    case backend.next_event.call(READ_MS)
      ok(found) ->
        case found
          some(event) -> deliver(inbox, Input.Event(event))
          none -> next
        end

      error(e) ->
        input: Input[Msg, E] = Input.Failed(e.message)
        deliver(inbox, input)
        return ok()
    end
  end

  ok()
end

# The inputs that wait (at most INBOX), or the first that comes before the next tick is due (none when it comes first),
# then the carried ones, which do not wait.
def pending[Msg, E](
  inbox: Channel[Input[Msg, E]],
  dues: Map[Int, Int],
  now: Int,
  carried: List[Input[Msg, E]],
) -> List[Input[Msg, E]]
  wait = IDLE_MS
  for due in dues.values
    wait = [wait, due - now].min.unwrap!
  end

  if not carried.empty?
    wait = 0
  end

  inputs: List[Input[Msg, E]] = []
  got = inbox.recv([wait, 0].max.unwrap!)
  while got.ok?
    inputs = inputs.push(got.unwrap!)
    break if inputs.size >= INBOX

    got = inbox.recv(0)
  end

  inputs + carried
end

def messages[Msg, E](input: Input[Msg, E], subs: List[Sub[Msg, E]]) -> List[Msg]
  case input
    Input.App(msg) -> [msg]
    Input.Event(event) -> subs.flat_map { |sub| event_message(sub, event) }
    Input.Failed(_) -> []
  end
end

def event_message[Msg, E](sub: Sub[Msg, E], event: E) -> List[Msg]
  case sub
    Sub.Events(message) -> [message.call(event)]
    Sub.Tick(_, _) -> []
  end
end

def tick_message[Msg, E](sub: Sub[Msg, E], dues: Map[Int, Int], now: Int) -> List[Msg]
  case sub
    Sub.Tick(ms, msg) ->
      return [msg] if due?(dues, period(ms), now)

      []
    Sub.Events(_) -> []
  end
end

def updated[M, Msg](update: Fn[M, Msg, Step[M, Msg]], model: M, msgs: List[Msg]) -> Step[M, Msg]
  step: Step[M, Msg] = Step(model: model)
  for msg in msgs
    # The messages after a quit never reach `update`.
    break if step.cmds.any?(&quit?)

    next_step = update.call(step.model, msg)
    step = Step(model: next_step.model, cmds: step.cmds + next_step.cmds)
  end

  step
end

# The due times of the tick periods of `subs`: a period kept keeps its time, a new one is due one period from now.
def scheduled[Msg, E](subs: List[Sub[Msg, E]], dues: Map[Int, Int], now: Int) -> Map[Int, Int]
  out: Map[Int, Int] = {}
  for sub in subs
    case sub
      Sub.Tick(ms, _) -> out = out.put(period(ms), dues.get(period(ms)).unwrap_or(now + period(ms)))
      Sub.Events(_) -> next
    end
  end

  out
end

# The periods that were due move one period on, or one period from now when the loop fell behind.
def advanced(dues: Map[Int, Int], now: Int) -> Map[Int, Int]
  out: Map[Int, Int] = {}
  for ms in dues.keys
    due = dues.get(ms).unwrap!
    if due <= now
      due = [due + ms, now + 1].max.unwrap!
    end

    out = out.put(ms, due)
  end

  out
end

def quit?[Msg](cmd: Cmd[Msg]) -> Bool
  case cmd
    Cmd.Quit -> true
    Cmd.Run(_), Cmd.Suspend(_) -> false
  end
end

def due?(dues: Map[Int, Int], ms: Int, now: Int) -> Bool = dues.get(ms).map { |due| due <= now }.unwrap_or(false)

def period(ms: Int) -> Int = [ms, MIN_TICK_MS].max.unwrap!
