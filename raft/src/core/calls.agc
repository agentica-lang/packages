## The calls that wait in a member, and what becomes of each: the commands whose entry is not applied yet, the reads
## that the core holds or that wait for the state to reach their index, and the calls that a follower handed to the
## leader. Each is answered once, or failed when the member is deposed, the term moves on, time runs out or the member
## ends. No task, no I/O: a rule takes the calls and what the member sees now and gives the next calls and the actions
## that the shell must do, in order.
##
## A caller of this member is a number, a token: the reply handles of the actor cannot enter pure code, so the shell
## keeps them by token and an action names the token it is for. A call that a member forwarded is the name of that
## member and its id.

import Types from "../types"
import Core from "core"
import Rpc from "rpc"

# A forwarded call, or a read that waits for the state to reach its index, is given up after this many election
# timeouts (in ticks) without an answer.
FORWARD_TICKS = 5
BUSY_TEXT = "raft: too many calls wait for an answer"
ENDED_TEXT = "raft: the member ended"

## Who waits for an answer: a caller of this member, by its token, or a member that forwarded the call of its own
## caller, by its id.
enum Who
  Local(Int)
  Remote(String, Int)
end

## What a call asks for: `Change` is an edit of the members (`Rpc.Ask.Edit`), which waits as a command does and is
## answered with no reply of the machine. An edit that changes nothing is answered as a read is.
enum Kind
  Command
  Read
  Change
end

## The three bounds of `max_pending`. A read that was confirmed and waits to be applied (`parked`) counts in the reads
## of a leader and in the calls that a follower forwarded, so a member never holds more than `max_pending` of each.
enum Lane
  Commands
  Reads
  Forwards
end

## A read that the core holds, whose caller is given up on at tick `until`. A `Change` is an edit that asks for what
## the list has already: it is a read, and once confirmed it waits for `floor`, the index of the last `Config` entry,
## to be applied too.
struct Asked
  who: Who
  until: Int
  kind: Kind
  floor: Int
end

## A call that waits for `applied` to reach its index, until tick `until`: a read, which is then served with the state,
## or a change, which is then done (a member that forwarded it is told the index). The caller of a read is of this
## member.
struct Parked
  index: Int
  who: Who
  until: Int
  kind: Kind
  committed: Bool
end

## A call that this follower forwarded to the leader `to` in term `term`, which it gives up on at tick `until`.
struct Outbound
  to: String
  term: Int
  until: Int
  kind: Kind
  token: Int
end

## `waiting` are the callers of the commands and changes that this member took, by the index of the entry, and `reads`
## those of its reads, by the id that the core was given. `outbound` are the calls that this follower handed to the
## leader, by the id that the leader answers with. `next_id` numbers tokens, reads and forwarded calls.
struct Calls
  next_id: Int
  max_pending: Int
  waiting: Map[Int, Who]
  reads: Map[Int, Asked]
  parked: List[Parked]
  outbound: Map[Int, Outbound]
end

## What the member shows now. `leader` is the one that a call would be forwarded to, `until` the tick at which a call
## that starts now is given up, and `applied` the last index that the state machine has applied.
struct View
  now: Int
  term: Int
  leader: Optional[String]
  until: Int
  applied: Int
end

## What the shell does. `Done` answers the command of a token, `Serve` the read of a token with the state, and `Fail`
## either with an error (the `Kind` says which table of reply handles holds the token). `Tell` answers a call that a
## member forwarded, and `Hand` forwards a call to the leader: if it does not go, `unsent` says so. `Abandon` tells the
## core the reads that nobody waits for any more, and `Confirm` gives the core the read of an edit that changes
## nothing.
enum Action
  Done(Int, Bytes)
  Fail(Kind, Int, String, String)
  Serve(Int)
  Tell(String, Int, Rpc.Answer)
  Hand(String, Rpc.Forward)
  Abandon(List[Int])
  Confirm(Int)
end

## What `arrive` makes of a call: a step (the call was handed to the leader or refused), or a call for the core to take
## as its own: a command, an edit of the members, or a read under the number of the core's own, in the calls that wait
## for it.
enum Arrival
  Settled(Step)
  Propose(Bytes, Who)
  Edit(Types.Edit, Who)
  Ask(Calls, Int)
end

## The next calls and what to do about them.
struct Step
  calls: Calls
  actions: List[Action]
end

## A number of the calls, and the calls that gave it.
struct Issued
  calls: Calls
  id: Int
end

def start(first_id: Int, max_pending: Int) -> Calls
  Calls(next_id: first_id, max_pending: max_pending, waiting: {}, reads: {}, parked: [], outbound: {})
end

def view(node: Core.Node, applied: Int) -> View
  View(
    now: Core.now(node),
    term: Core.term(node),
    leader: Core.forward_to(node),
    until: Core.expiry(node, FORWARD_TICKS),
    applied: applied,
  )
end

## A token for a caller of this member.
def issue(calls: Calls) -> Issued = Issued(calls: calls.with(next_id: calls.next_id + 1), id: calls.next_id)

## Whether a call of this lane may come in: the one rule of `max_pending`.
def room?(calls: Calls, lane: Lane) -> Bool = pending(calls, lane) < calls.max_pending

## A call comes to this member, from a caller of its own or from a member that forwarded it. A follower that knows the
## leader forwards the call of its caller, once; every other call is taken as the member's own, so a node that does
## not lead refuses it with `NotLeader` and a call never goes further than one hop.
def arrive(calls: Calls, view: View, who: Who, ask: Rpc.Ask) -> Arrival
  case who
    Who.Local(token) ->
      case view.leader
        some(leader) -> Arrival.Settled(forward(calls, view, leader, token, ask))
        none -> take(calls, view, who, ask)
      end

    Who.Remote(_, _) -> take(calls, view, who, ask)
  end
end

## The call that `Hand` did not get to the leader, for the reason of `kind`: nothing was done, and the caller can ask
## again.
def unsent(calls: Calls, id: Int, kind: String) -> Step
  case calls.outbound.get(id)
    some(out) ->
      Step(
        calls: calls.with(outbound: calls.outbound.delete(id)),
        actions: [Action.Fail(out.kind, out.token, unsent_kind(kind), "raft: the call did not reach #{out.to}")],
      )

    none -> idle(calls)
  end
end

## What an effect of the core means for the calls. `client` is the caller of the command that was the input of the
## step.
def hear(calls: Calls, view: View, effect: Core.Effect, client: Optional[Who]) -> Step
  case effect
    Core.Effect.Accepted(index, _) -> accepted(calls, index, client)
    Core.Effect.NotLeader(leader) -> refused(calls, client, Types.NOT_LEADER, not_leader(leader))
    Core.Effect.Rejected(kind, text) -> refused(calls, client, kind, text)
    Core.Effect.Settled(index) -> settled(calls, view, index, client)
    Core.Effect.ReadReady(id, index) -> ready(calls, view, id, index)
    Core.Effect.ReadFailed(id, leader) -> unread(calls, id, not_leader(leader))
    Core.Effect.Deposed -> deposed(calls, view)
    Core.Effect.SaveVote(_, _) -> idle(calls)
    Core.Effect.SaveCommit(_, _) -> idle(calls)
    Core.Effect.Persist(_, _) -> idle(calls)
    Core.Effect.Send(_, _) -> idle(calls)
    Core.Effect.Apply(_) -> idle(calls)
    Core.Effect.Snapshot(_, _) -> idle(calls)
    Core.Effect.SaveSnapshot(_, _) -> idle(calls)
    Core.Effect.Restore(_) -> idle(calls)
  end
end

## The state machine applied the command at `index` and answered `reply`: its caller gets it.
def applied(calls: Calls, index: Int, reply: Bytes) -> Step
  case calls.waiting.get(index)
    some(who) -> Step(calls: calls.with(waiting: calls.waiting.delete(index)), actions: [done(who, reply)])
    none -> idle(calls)
  end
end

## The `Config` entry at `index` is applied, so it is committed: the callers that wait for it are told. A caller of this
## member is done, and a member that forwarded the call is told the index, which it waits to apply in its own state.
def applied_change(calls: Calls, index: Int) -> Step
  case calls.waiting.get(index)
    some(who) -> Step(calls: calls.with(waiting: calls.waiting.delete(index)), actions: [changed(who, index)])
    none -> idle(calls)
  end
end

## What the leader answered a call of this follower: its caller gets the answer, or a read waits for the index.
def answered(calls: Calls, view: View, from: String, reply: Rpc.Forwarded) -> Step
  case calls.outbound.get(reply.id)
    some(out) if out.to == from ->
      finished = finish(calls.with(outbound: calls.outbound.delete(reply.id)), view, out, reply.answer)
      freed = released(finished.calls, view.applied)
      Step(calls: freed.calls, actions: finished.actions + freed.actions)

    _ -> idle(calls)
  end
end

## The reads whose index the state has reached are answered with the state, and the calls that cannot be answered any
## more are failed.
def settle(calls: Calls, view: View) -> Step
  if calls.parked.empty? and calls.outbound.empty? and calls.reads.empty?
    idle(calls)
  else
    freed = released(calls, view.applied)
    lapsed = expired(freed.calls, view)
    Step(calls: lapsed.calls, actions: freed.actions + lapsed.actions)
  end
end

## The member ends: every caller of its own that still waits gets `raft.closed`, or the error that ended the member
## (`raft.unsupported_version`), which is its kind and its text.
def closed(calls: Calls, kind: String = Types.CLOSED, text: String = ENDED_TEXT) -> List[Action]
  gone = ->(call: Kind, token: Int) { Action.Fail(call, token, kind, text) }
  commands = calls.waiting.values.flat_map(->(who) { local(who) }).map(->(token) { gone.call(Kind.Command, token) })
  reads = calls.reads.values.flat_map(->(asked) { local(asked.who).map(->(token) { gone.call(asked.kind, token) }) })
  parked = calls.parked.flat_map(->(read) { local(read.who).map(->(token) { gone.call(read.kind, token) }) })
  forwarded = calls.outbound.values.map(->(out) { gone.call(out.kind, out.token) })
  commands + reads + parked + forwarded
end

private

def idle(calls: Calls) -> Step = Step(calls: calls, actions: [])

def pending(calls: Calls, lane: Lane) -> Int
  case lane
    Lane.Commands -> calls.waiting.size
    Lane.Reads -> calls.reads.size + calls.parked.size
    Lane.Forwards -> calls.outbound.size + calls.parked.size
  end
end

# The call of `who` waits for `applied` to reach `index`.
def park(calls: Calls, index: Int, who: Who, until: Int, kind: Kind, committed: Bool = false) -> Calls
  calls.with(parked: calls.parked.push(Parked(index: index, who: who, until: until, kind: kind, committed: committed)))
end

def changed(who: Who, index: Int) -> Action
  case who
    Who.Local(token) -> Action.Done(token, "".bytes)
    Who.Remote(from, id) -> Action.Tell(from, id, Rpc.Answer.Index(index))
  end
end

def local(who: Who) -> List[Int]
  case who
    Who.Local(token) -> [token]
    Who.Remote(_, _) -> []
  end
end

def not_leader(leader: Optional[String]) -> String
  case leader
    some(name) -> "raft: not the leader, which is #{name}"
    none -> "raft: not the leader, and no leader is known"
  end
end

def unsent_kind(kind: String) -> String
  if kind == Types.TOO_LARGE
    Types.TOO_LARGE
  else
    Types.NOT_LEADER
  end
end

def refuse(call: Kind, who: Who, kind: String, text: String) -> Action
  case who
    Who.Local(token) -> Action.Fail(call, token, kind, text)
    Who.Remote(from, id) -> Action.Tell(from, id, Rpc.Answer.Failed(kind))
  end
end

def done(who: Who, reply: Bytes) -> Action
  case who
    Who.Local(token) -> Action.Done(token, reply)
    Who.Remote(from, id) -> Action.Tell(from, id, Rpc.Answer.Reply(reply))
  end
end

def busy(calls: Calls, call: Kind, who: Who) -> Step
  Step(calls: calls, actions: [refuse(call, who, Types.BUSY, BUSY_TEXT)])
end

def kind_of(ask: Rpc.Ask) -> Kind
  case ask
    Rpc.Ask.Command(_) -> Kind.Command
    Rpc.Ask.Read -> Kind.Read
    Rpc.Ask.Edit(_) -> Kind.Change
  end
end

# The call goes to the leader as a message, and its caller waits in `outbound`.
def forward(calls: Calls, view: View, leader: String, token: Int, ask: Rpc.Ask) -> Step
  return busy(calls, kind_of(ask), Who.Local(token)) if not room?(calls, Lane.Forwards)

  issued = issue(calls)
  out = Outbound(to: leader, term: view.term, until: view.until, kind: kind_of(ask), token: token)
  Step(
    calls: issued.calls.with(outbound: issued.calls.outbound.put(issued.id, out)),
    actions: [Action.Hand(leader, Rpc.Forward(id: issued.id, ask: ask))],
  )
end

# The core takes the call as its own; a read goes under a number of the core's own, which maps to who waits for it.
def take(calls: Calls, view: View, who: Who, ask: Rpc.Ask) -> Arrival
  case ask
    Rpc.Ask.Command(bytes) ->
      if room?(calls, Lane.Commands)
        Arrival.Propose(bytes, who)
      else
        Arrival.Settled(busy(calls, Kind.Command, who))
      end

    Rpc.Ask.Edit(edit) ->
      if room?(calls, Lane.Commands)
        Arrival.Edit(edit, who)
      else
        Arrival.Settled(busy(calls, Kind.Change, who))
      end

    Rpc.Ask.Read ->
      if room?(calls, Lane.Reads)
        issued = issue(calls)
        asked = Asked(who: who, until: view.until, kind: Kind.Read, floor: 0)
        Arrival.Ask(issued.calls.with(reads: issued.calls.reads.put(issued.id, asked)), issued.id)
      else
        Arrival.Settled(busy(calls, Kind.Read, who))
      end
  end
end

def accepted(calls: Calls, index: Int, client: Optional[Who]) -> Step
  case client
    some(who) -> idle(calls.with(waiting: calls.waiting.put(index, who)))
    none -> idle(calls)
  end
end

# An edit that asks for what the list has already is answered as a read is: not before a majority confirms that this
# member still leads, and then when the last `Config` entry is applied. A leader that was replaced and does not know it
# would otherwise say ok to what is no longer so.
def settled(calls: Calls, view: View, floor: Int, client: Optional[Who]) -> Step
  case client
    some(who) ->
      if room?(calls, Lane.Reads)
        issued = issue(calls)
        asked = Asked(who: who, until: view.until, kind: Kind.Change, floor: floor)
        Step(
          calls: issued.calls.with(reads: issued.calls.reads.put(issued.id, asked)),
          actions: [Action.Confirm(issued.id)],
        )
      else
        busy(calls, Kind.Change, who)
      end

    none -> idle(calls)
  end
end

def refused(calls: Calls, client: Optional[Who], kind: String, text: String) -> Step
  case client
    some(who) -> Step(calls: calls, actions: [refuse(Kind.Command, who, kind, text)])
    none -> idle(calls)
  end
end

# A read that a majority has confirmed: the leader gives the index to the member that asked, or answers its own caller
# once it has applied up to it (`released`). An edit that changes nothing waits here for the last `Config` entry too,
# also for a member that forwarded it, as a leader that is replaced before it applies that entry must not answer ok.
def ready(calls: Calls, view: View, id: Int, index: Int) -> Step
  case calls.reads.get(id)
    some(asked) ->
      dropped = calls.with(reads: calls.reads.delete(id))
      case asked.who
        Who.Remote(from, remote) if asked.kind == Kind.Read ->
          Step(calls: dropped, actions: [Action.Tell(from, remote, Rpc.Answer.Index(index))])

        _ -> idle(park(dropped, [index, asked.floor].max.unwrap!, asked.who, view.until, asked.kind))
      end

    none -> idle(calls)
  end
end

def unread(calls: Calls, id: Int, text: String) -> Step
  case calls.reads.get(id)
    some(asked) ->
      Step(
        calls: calls.with(reads: calls.reads.delete(id)),
        actions: [refuse(asked.kind, asked.who, Types.NOT_LEADER, text)],
      )

    none -> idle(calls)
  end
end

# A member that stopped leading holds no caller's call: a read has no effect and can be asked again, and nor has
# an edit that changes nothing, which waits for an entry that its successor may replace. But the entry of a command or
# change that it took may be committed by its successor, or lost, and nobody here will learn which. A change that the
# leader gave this member as an index is committed, so it stays parked until it is applied or expires, as a read.
def deposed(calls: Calls, view: View) -> Step
  # What the state has applied is answered first, as when the entry that removes the leader is the one it waited for.
  freed = released(calls, view.applied)
  refused = refusing(freed.calls)
  Step(calls: refused.calls, actions: freed.actions + refused.actions)
end

def refusing(calls: Calls) -> Step
  commands = calls.waiting.values.map(
    ->(who) {
      refuse(Kind.Command, who, Types.UNKNOWN, "raft: the leader was deposed before the command or change was applied")
    },
  )

  reads = calls.reads.values.map(->(asked) { refuse(asked.kind, asked.who, Types.NOT_LEADER, not_leader(none)) })
  edits = calls.parked.select(->(read) { read.kind == Kind.Change and not read.committed })
  waiting = edits.map(->(read) { refuse(Kind.Change, read.who, Types.NOT_LEADER, not_leader(none)) })
  Step(
    calls: calls.with(
      waiting: {},
      reads: {},
      parked: calls.parked.select(->(read) { read.kind != Kind.Change or read.committed }),
    ),
    actions: commands + reads + waiting,
  )
end

def finish(calls: Calls, view: View, out: Outbound, answer: Rpc.Answer) -> Step
  case out.kind
    Kind.Command -> Step(calls: calls, actions: [command_answer(out.token, answer)])
    Kind.Change -> change_answer(calls, view, out, answer)
    Kind.Read ->
      case answer
        Rpc.Answer.Index(index) -> idle(park(calls, index, Who.Local(out.token), view.until, Kind.Read))

        Rpc.Answer.Failed(kind) ->
          Step(calls: calls, actions: [Action.Fail(Kind.Read, out.token, kind, "raft: the leader refused the read")])

        Rpc.Answer.Reply(_) ->
          Step(
            calls: calls,
            actions: [Action.Fail(Kind.Read, out.token, Types.CORRUPT, "raft: the leader gave a reply to a read")],
          )
      end
  end
end

# The leader tells the index of the entry of the change, and the caller waits until its own state has applied it.
def change_answer(calls: Calls, view: View, out: Outbound, answer: Rpc.Answer) -> Step
  case answer
    Rpc.Answer.Index(index) -> idle(park(calls, index, Who.Local(out.token), view.until, Kind.Change, true))

    Rpc.Answer.Failed(kind) ->
      Step(calls: calls, actions: [Action.Fail(Kind.Change, out.token, kind, "raft: the leader refused the change")])

    Rpc.Answer.Reply(_) ->
      Step(
        calls: calls,
        actions: [Action.Fail(Kind.Change, out.token, Types.CORRUPT, "raft: the leader gave a reply to a change")],
      )
  end
end

def command_answer(token: Int, answer: Rpc.Answer) -> Action
  case answer
    Rpc.Answer.Reply(bytes) -> Action.Done(token, bytes)
    Rpc.Answer.Failed(kind) -> Action.Fail(Kind.Command, token, kind, "raft: the leader refused the command")
    Rpc.Answer.Index(_) ->
      Action.Fail(Kind.Command, token, Types.CORRUPT, "raft: the leader gave a read index to a command")
  end
end

def reached(read: Parked) -> List[Action]
  case read.kind
    Kind.Read -> local(read.who).map(->(token) { Action.Serve(token) })
    _ -> [changed(read.who, read.index)]
  end
end

def released(calls: Calls, applied: Int) -> Step
  due = calls.parked.select(->(read) { read.index <= applied })
  Step(
    calls: calls.with(parked: calls.parked.select(->(read) { read.index > applied })),
    actions: due.flat_map(&reached),
  )
end

# A call whose leader is not the one it was given to (the term moved on) may have been done, if it is a command: its
# caller is told so, as for a command that the leader was deposed with. A read is told to ask again. A call that is
# too old is a timeout.
def expired(calls: Calls, view: View) -> Step
  actions: List[Action] = []
  kept = calls.outbound
  for id in calls.outbound.keys
    out = calls.outbound[id]
    if view.term != out.term or view.leader != some(out.to)
      actions = actions.push(
        Action.Fail(out.kind, out.token, moved_kind(out.kind), "raft: the leader changed before it answered"),
      )

      kept = kept.delete(id)
    elsif view.now >= out.until
      actions = actions.push(
        Action.Fail(out.kind, out.token, Types.TIMEOUT, "raft: the leader did not answer in time"),
      )

      kept = kept.delete(id)
    end
  end

  for read in calls.parked.select(->(read) { view.now >= read.until })
    actions = actions.push(
      refuse(read.kind, read.who, Types.TIMEOUT, "raft: the state did not reach the index in time"),
    )
  end

  abandoned = calls.reads.keys.select(->(id) { view.now >= calls.reads[id].until })
  for id in abandoned
    actions = actions.push(
      refuse(calls.reads[id].kind, calls.reads[id].who, Types.TIMEOUT, "raft: the read was not confirmed in time"),
    )
  end

  # The core drops what it holds for them: a cut-off leader would otherwise keep every read that was asked of it.
  if not abandoned.empty?
    actions = actions.push(Action.Abandon(abandoned))
  end

  Step(
    calls: calls.with(
      reads: abandoned.reduce(calls.reads, ->(table, id) { table.delete(id) }),
      outbound: kept,
      parked: calls.parked.select(->(read) { view.now < read.until }),
    ),
    actions: actions,
  )
end

def moved_kind(kind: Kind) -> String
  case kind
    Kind.Command -> Types.UNKNOWN
    Kind.Read -> Types.NOT_LEADER
    Kind.Change -> Types.UNKNOWN
  end
end
