## The shell of a member for the simulator: what `Effects` and `Inbound` do with the rules of `Calls`, with no actor,
## no storage and no transport, and a ledger of the calls that clients made, to check every answer against. The state
## machine of the simulator answers a command with the command itself.
##
## What the ledger proves: a call is answered once; a command is answered with its own bytes, and only when the run
## has committed it; a read is served only when the node has applied what the run had committed when the call was made
## (a read that went through a follower too: the state that it is served with is never behind the index of the leader);
## the kind of a failure is one of the package, and a call that the node put in its log is never told that nothing was
## done. An edit of the members is a call: ok only when the run committed it (or, if the list had it, a majority
## confirmed the leader) and the node applied the entry. A member that ends fails what it holds with `raft.closed`.
##
## The rules are those of `Calls`, but the loop that gives them the effects of the core is written again here, as
## `Effects.carry` has the state machine and the storage in it. Not modeled: the reply handles (a caller that gave up),
## the state machine of the user (it answers with the command), a transport that refuses a message (`unsent`) and the
## storage. A `Forward` is never repeated by the simulated network: the leader keeps no id of the calls it took, so a
## command that came twice would be done twice (memnet and net do not repeat messages).

import Calls from "../src/core/calls"
import Core from "../src/core/core"
import Invariants from "invariants"
import Rpc from "../src/core/rpc"
import Types from "../src/types"

## The bound of `max_pending` of a node of the simulator, low enough for a run to reach it. The numbers of the calls
## start high, so that a read of a shell never has the number of a read that the simulator asked of the core, and each
## start of a node has a range of its own, so that the calls of two starts are never mistaken.
MAX_PENDING = 3
FIRST_ID = 1_000_000
RANGE = 100_000
NOTHING_DONE = [
  Types.NOT_LEADER,
  Types.CHANGE_NOT_PERMITTED,
  Types.ARGUMENT,
  Types.ALREADY_MEMBER,
  Types.BUSY,
  Types.TOO_LARGE,
]

## `applied` is the last index that the state machine of the node has applied since it started.
struct Shell
  calls: Calls.Calls
  applied: Int
end

## A call that a client made: a command with its bytes, or a read, which must show `floor` entries, and the index that
## the leader gave it when it has (0 before). An `edit` of the members is answered ok only when the last list that the
## run had committed at the call, or one that it committed later, has what it asks for. `entered` is set when this node
## put the call in its log, after which no error that says that nothing was done may answer it.
struct Asked
  read: Bool
  payload: Bytes
  floor: Int
  index: Int
  edit: Optional[Types.Edit] = none
  entered: Bool = false
end

## The calls that clients made by "node/token", what became of each ("done", "serve" or the kind of its failure), and
## how many were made and how many were handed to a leader.
struct Ledger
  asked: Map[String, Asked]
  outcomes: Map[String, String]
  made: Int
  handed: Int
end

## A message to a node by name.
struct Sent
  to: String
  message: Rpc.Message
end

## An input for the core of the node, with the caller of the command that is the input.
struct Next
  input: Core.Input
  client: Optional[Calls.Who]
end

## What the shell did: its new state and ledger, the messages it sent and the inputs that the core is to take.
struct Carried
  shell: Shell
  ledger: Ledger
  sent: List[Sent]
  inputs: List[Next]
end

## A call that a client made, and where it waits.
struct Asking
  shell: Shell
  ledger: Ledger
  who: Calls.Who
  ask: Rpc.Ask
end

## The shell of the node at its start number `start`.
def new(start: Int) -> Shell = Shell(calls: Calls.start(FIRST_ID + start * RANGE, MAX_PENDING), applied: 0)

def empty() -> Ledger = Ledger(asked: {}, outcomes: {}, made: 0, handed: 0)

## The calls that nobody has answered yet, by "node/token".
def pending(ledger: Ledger) -> List[String] = ledger.asked.keys.select(->(key) { not ledger.outcomes.has_key?(key) })

## A client makes a call to node `i`, when the run has committed `floor` entries.
def asking(shell: Shell, ledger: Ledger, i: Int, read: Bool, floor: Int, edit: Optional[Types.Edit] = none) -> Asking
  issued = Calls.issue(shell.calls)
  payload = Bytes.from_list([(ledger.made / 256) % 256, ledger.made % 256]).unwrap!
  made = ledger.with(
    asked: ledger.asked.put(
      key(i, issued.id),
      Asked(read: read, payload: payload, floor: floor, index: 0, edit: edit),
    ),
    made: ledger.made + 1,
  )

  Asking(
    shell: shell.with(calls: issued.calls),
    ledger: made,
    who: Calls.Who.Local(issued.id),
    ask: ask_of(read, payload, edit),
  )
end

## The call comes to the node.
def arrive(c: Carried, i: Int, h: Invariants.History, node: Core.Node, who: Calls.Who, ask: Rpc.Ask) -> Result[Carried]
  case Calls.arrive(c.shell.calls, Calls.view(node, c.shell.applied), who, ask)
    Calls.Arrival.Settled(step) -> enact(c, i, h, step)
    Calls.Arrival.Propose(bytes, caller) ->
      ok(c.with(inputs: c.inputs.push(Next(input: Core.Input.Propose(bytes), client: some(caller)))))

    Calls.Arrival.Edit(edit, caller) ->
      ok(c.with(inputs: c.inputs.push(Next(input: Core.Input.Edit(edit), client: some(caller)))))

    Calls.Arrival.Ask(calls, id) ->
      held = c.with(shell: c.shell.with(calls: calls))
      ok(held.with(inputs: held.inputs.push(Next(input: Core.Input.Read(id), client: none))))
  end
end

## A member forwarded a call to the node.
def forwarded(
  c: Carried,
  i: Int,
  h: Invariants.History,
  node: Core.Node,
  from: String,
  forward: Rpc.Forward,
) -> Result[Carried]
  if Core.knows?(node, from)
    arrive(c, i, h, node, Calls.Who.Remote(from, forward.id), forward.ask)
  else
    ok(c)
  end
end

## The leader answered a call that the node forwarded.
def answered(
  c: Carried,
  i: Int,
  h: Invariants.History,
  node: Core.Node,
  from: String,
  reply: Rpc.Forwarded,
) -> Result[Carried]
  indexed = case reply.answer
    Rpc.Answer.Index(index) -> forwarded_at(c, i, reply.id, index)
    Rpc.Answer.Reply(_) -> c
    Rpc.Answer.Failed(_) -> c
  end

  enact(indexed, i, h, Calls.answered(c.shell.calls, Calls.view(node, c.shell.applied), from, reply))
end

## The effects of a step of the core of the node, as the shell takes them: what each means for the calls, the entries
## applied to the state machine, and then what has become of time.
def stepped(
  c: Carried,
  i: Int,
  h: Invariants.History,
  node: Core.Node,
  effects: List[Core.Effect],
  client: Optional[Calls.Who],
) -> Result[Carried]
  if idle?(c.shell.calls) and client.none?
    return ok(c.with(shell: c.shell.with(applied: applied_to(c.shell.applied, effects))))
  end

  current = c
  for effect in effects
    case effect
      Core.Effect.Apply(entries) -> current = try applying(current, i, h, node, entries)
      Core.Effect.Restore(snapshot) -> current = current.with(shell: current.shell.with(applied: snapshot.index))
      Core.Effect.Accepted(_, _) ->
        current = entered(current, i, client)
        current = try enact(current, i, h, Calls.hear(current.shell.calls, view(current, node), effect, client))

      Core.Effect.ReadReady(id, index) ->
        current = read_at(current, i, id, index)
        current = try enact(current, i, h, Calls.hear(current.shell.calls, view(current, node), effect, client))

      _ -> current = try enact(current, i, h, Calls.hear(current.shell.calls, view(current, node), effect, client))
    end
  end

  enact(current, i, h, Calls.settle(current.shell.calls, view(current, node)))
end

## A node that starts again has lost its calls, as an actor that ends does: its callers get `raft.closed`. It has
## applied what its snapshot holds, up to `applied`.
def closing(c: Carried, i: Int, h: Invariants.History, start: Int, applied: Int) -> Result[Carried]
  ended = try enact(c, i, h, Calls.Step(calls: c.shell.calls, actions: Calls.closed(c.shell.calls)))
  ok(ended.with(shell: new(start).with(applied: applied)))
end

def carried(shell: Shell, ledger: Ledger) -> Carried = Carried(shell: shell, ledger: ledger, sent: [], inputs: [])

private

# With nothing held and no caller, no rule has anything to do but follow the state machine: most steps of a run.
def idle?(calls: Calls.Calls) -> Bool
  calls.waiting.empty? and calls.reads.empty? and calls.parked.empty? and calls.outbound.empty?
end

def applied_to(applied: Int, effects: List[Core.Effect]) -> Int
  effects.reduce(
    applied,
    ->(index, effect) {
      case effect
        Core.Effect.Apply(entries) -> entries[entries.size - 1].index
        Core.Effect.Restore(snapshot) -> snapshot.index
        _ -> index
      end
    },
  )
end

def key(i: Int, token: Int) -> String = "#{i}/#{token}"

def view(c: Carried, node: Core.Node) -> Calls.View = Calls.view(node, c.shell.applied)

def applying(c: Carried, i: Int, h: Invariants.History, node: Core.Node, entries: List[Types.Entry]) -> Result[Carried]
  current = c
  for entry in entries
    if entry.kind == Types.EntryKind.Command
      current = try enact(current, i, h, Calls.applied(current.shell.calls, entry.index, entry.data))
    end

    current = current.with(shell: current.shell.with(applied: entry.index))
    if entry.kind == Types.EntryKind.Config
      current = try enact(current, i, h, Calls.applied_change(current.shell.calls, entry.index))
    end
  end

  ok(current)
end

def enact(c: Carried, i: Int, h: Invariants.History, step: Calls.Step) -> Result[Carried]
  current = c.with(shell: c.shell.with(calls: step.calls))
  for action in step.actions
    current = try act(current, i, h, action)
  end

  ok(current)
end

def act(c: Carried, i: Int, h: Invariants.History, action: Calls.Action) -> Result[Carried]
  case action
    Calls.Action.Done(token, reply) ->
      try commanded(c, i, h, token, reply)
      answering(c, i, token, "done")

    Calls.Action.Fail(call, token, kind, _) ->
      try Invariants.must(Types.KINDS.include?(kind), "node #{i} failed a call with the kind #{kind}")
      asked = try asked_as(c, i, token, call)
      try Invariants.must(
        not (asked.entered and NOTHING_DONE.include?(kind)),
        "node #{i} said #{kind}, that nothing was done, to the call #{token} that it put in its log",
      )

      answering(c, i, token, kind)

    Calls.Action.Serve(token) ->
      try served(c, i, token)
      answering(c, i, token, "serve")

    Calls.Action.Tell(to, id, answer) ->
      reply = Rpc.Message.Forwarded(Rpc.Forwarded(id: id, answer: answer))
      ok(c.with(sent: c.sent.push(Sent(to: to, message: reply))))

    Calls.Action.Hand(to, forward) ->
      sent = c.sent.push(Sent(to: to, message: Rpc.Message.Forward(forward)))
      ok(c.with(sent: sent, ledger: c.ledger.with(handed: c.ledger.handed + 1)))

    Calls.Action.Abandon(ids) -> ok(c.with(inputs: c.inputs.push(Next(input: Core.Input.Abandon(ids), client: none))))
    Calls.Action.Confirm(id) -> ok(c.with(inputs: c.inputs.push(Next(input: Core.Input.Read(id), client: none))))
  end
end

# The call of a client of this node went into its log.
def entered(c: Carried, i: Int, client: Optional[Calls.Who]) -> Carried
  case client
    some(Calls.Who.Local(token)) ->
      at = key(i, token)
      case c.ledger.asked.get(at)
        some(asked) -> c.with(ledger: c.ledger.with(asked: c.ledger.asked.put(at, asked.with(entered: true))))
        none -> c
      end

    _ -> c
  end
end

# The index that the leader gave to a read.
def given(c: Carried, i: Int, token: Int, index: Int) -> Carried
  at = key(i, token)
  case c.ledger.asked.get(at)
    some(asked) -> c.with(ledger: c.ledger.with(asked: c.ledger.asked.put(at, asked.with(index: index))))
    none -> c
  end
end

# The index that the leader gave to a read that this node forwarded.
def forwarded_at(c: Carried, i: Int, id: Int, index: Int) -> Carried
  case c.shell.calls.outbound.get(id)
    some(out) -> given(c, i, out.token, index)
    none -> c
  end
end

# The index that a confirmed read of this node was given, when its caller is one of its own.
def read_at(c: Carried, i: Int, id: Int, index: Int) -> Carried
  case c.shell.calls.reads.get(id)
    some(asked) ->
      case asked.who
        Calls.Who.Local(token) -> given(c, i, token, index)
        Calls.Who.Remote(_, _) -> c
      end

    none -> c
  end
end

def ask_of(read: Bool, payload: Bytes, edit: Optional[Types.Edit]) -> Rpc.Ask
  case edit
    some(change) -> Rpc.Ask.Edit(change)
    none ->
      if read
        Rpc.Ask.Read
      else
        Rpc.Ask.Command(payload)
      end
  end
end

def made(c: Carried, i: Int, token: Int) -> Result[Asked]
  c.ledger.asked.get(key(i, token)).to_result("node #{i} answered a call, #{token}, that nobody made")
end

# A failure says that its token is of the kind that the client made.
def asked_as(c: Carried, i: Int, token: Int, call: Calls.Kind) -> Result[Asked]
  asked = try made(c, i, token)
  try Invariants.must(asked.read == (call == Calls.Kind.Read), "node #{i} failed the call #{token} as another kind")
  ok(asked)
end

# An edit is answered ok only when a list that the run committed has what it asks for, and this node applied the entry:
# the last list committed when it was asked, or one committed after that. An edit that changes nothing is answered
# after the leader confirmed that it leads, so a leader that was replaced never says ok to what is no longer so.
def edited(c: Carried, i: Int, h: Invariants.History, token: Int, edit: Types.Edit, floor: Int) -> Result[Void]
  later = (
    h.committed
      .drop(floor)
      .select(->(entry) { entry.kind == Types.EntryKind.Config and entry.index <= c.shell.applied })
  )

  lists = (
    later.map(->(entry) { Invariants.decoded(entry).unwrap_or(Types.voters([])) }) +
    [Invariants.members_after(h.committed, floor, h.initial)]
  )

  Invariants.must(
    lists.any?(->(members) { asks?(edit, members) }),
    "node #{i} answered ok to the edit #{token}, and no list that the run committed has it",
  )
end

def asks?(edit: Types.Edit, members: List[Types.Member]) -> Bool
  case edit
    Types.Edit.Add(name, uid) -> members.any?(->(held) { held.name == name and held.uid == uid })
    Types.Edit.Remove(name) -> not members.any?(->(held) { held.name == name })
  end
end

# A command is answered with its own bytes, and only once the run has committed it.
def commanded(c: Carried, i: Int, h: Invariants.History, token: Int, reply: Bytes) -> Result[Void]
  asked = try made(c, i, token)
  case asked.edit
    some(edit) -> return edited(c, i, h, token, edit, asked.floor)
    none -> nil
  end

  try Invariants.must(not asked.read, "node #{i} answered a read, #{token}, as a command")
  try Invariants.must(reply == asked.payload, "node #{i} answered the command #{token} with the bytes of another")
  committed = h.committed.select(->(entry) { entry.data == asked.payload }).size
  Invariants.must(
    committed == 1,
    "node #{i} answered the command #{token}, which the run has committed #{committed} times",
  )
end

# A read shows what the run had committed when it was made.
def served(c: Carried, i: Int, token: Int) -> Result[Void]
  asked = try made(c, i, token)
  try Invariants.must(asked.read, "node #{i} served a command, #{token}, as a read")
  try Invariants.must(
    c.shell.applied >= asked.floor,
    "node #{i} served the read #{token} after #{c.shell.applied} entries, when the run had committed #{asked.floor}",
  )

  Invariants.must(
    c.shell.applied >= asked.index,
    "node #{i} served the read #{token} after #{c.shell.applied} entries, when its read index was #{asked.index}",
  )
end

# A call is answered once.
def answering(c: Carried, i: Int, token: Int, outcome: String) -> Result[Carried]
  at = key(i, token)
  try made(c, i, token)
  try Invariants.must(not c.ledger.outcomes.has_key?(at), "node #{i} answered the call #{token} twice")
  ok(c.with(ledger: c.ledger.with(outcomes: c.ledger.outcomes.put(at, outcome))))
end
