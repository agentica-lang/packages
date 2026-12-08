## The pure core of a member: one input in, the next node and its effects out. No task, no I/O, no clock.
##
## Time comes in as `Tick(now)`, a count of ticks that never goes back, and the randomness of the election timeouts
## from the seed that the node carries, so the same inputs always give the same outputs. A node that crashes and comes
## back with `recover` has only what `SaveVote` told the shell to keep.
##
## This part has the elections of sections 5.2 and 5.4.1 of the Raft paper. A leader sends heartbeats; what a follower
## does with the entries of an AppendEntries, and what a leader does with its replies, comes with the replication.

import Log from "log"
import Rng from "rng"
import Rpc from "rpc"
import Types from "types"

## The options of a node. The times are in ticks: a follower that hears nothing for a time between `election_min` and
## `election_max` (drawn again each time) starts an election, and a leader sends a heartbeat every `heartbeat`. For the
## paper's rule that the heartbeat is much shorter than the timeout, `heartbeat` must be below `election_min`.
##
## `me` is one of `members`, which lists every member of the group once. `seed` starts the random numbers of the
## timeouts; only its low 32 bits count, and the name `me` is mixed in. See `recover` for what to pass.
struct Config
  me: String
  members: List[String]
  election_min: Int
  election_max: Int
  heartbeat: Int
  seed: Int
end

## What a node keeps across a crash: the term and the vote that `SaveVote` wrote, and its log.
struct Saved
  term: Int
  voted_for: Optional[String]
  log: Log.Log
end

## `Follower` holds the leader it follows, when it knows one; `Candidate` holds the members that voted for it, itself
## included.
enum Role
  Follower(Optional[String])
  Candidate(List[String])
  Leader
end

## `peers` are the members but `me`. `deadline` is the tick at which a follower or a candidate starts an election and
## `heartbeat_at` the tick of the next heartbeat of a leader.
struct Node
  config: Config
  peers: List[String]
  term: Int
  voted_for: Optional[String]
  role: Role
  log: Log.Log
  now: Int
  deadline: Int
  heartbeat_at: Int
  rng: Int
end

## What a node is told: the clock reached `now` ticks (never backwards: an earlier `now` changes nothing), or a message
## came from a member.
enum Input
  Tick(Int)
  Received(String, Rpc.Message)
end

## `SaveVote` is the term and the vote to write to disk. The shell writes it before it carries out the effects that
## follow it, so a message never leaves before the term and vote it depends on are safe. `Send` is a message to send
## to a member, at most once.
enum Effect
  SaveVote(Int, Optional[String])
  Send(String, Rpc.Message)
end

## The node after an input, and what the shell must do, in order.
struct Stepped
  node: Node
  effects: List[Effect]
end

## A node that starts at tick `now` with an empty log, as a follower in term 0. An error of kind `raft.argument` when
## the options do not hold: `me` is not one of the `members`, a member is twice in them, or the times are not
## `0 < heartbeat < election_min <= election_max`.
def start(config: Config, now: Int) -> Result[Node]
  recover(config, now, Saved(term: 0, voted_for: none, log: Log.empty()))
end

## A node that comes back after a crash: a follower with what it had saved, and a new election timeout. An error of
## kind `raft.corrupt` when what was saved cannot be: a vote for a node that is not a member, or a term below the last
## term of the log.
##
## The core does not keep its random numbers across a crash, so the member passes fresh entropy as `config.seed` on
## every start and every recover (a time or a random number, never a constant). The same seed gives the same
## timeouts as before the crash, and members that restart together would then tie again.
def recover(config: Config, now: Int, saved: Saved) -> Result[Node]
  try check(config)
  try verify(config, saved)
  node = Node(
    config: config,
    peers: config.members.select(->(member) { member != config.me }),
    term: saved.term,
    voted_for: saved.voted_for,
    role: Role.Follower(none),
    log: saved.log,
    now: now,
    deadline: now,
    heartbeat_at: now,
    rng: Rng.seed(config.seed, config.me),
  )

  ok(arm(node))
end

## What `recover` needs to bring the node back.
def saved(node: Node) -> Saved = Saved(term: node.term, voted_for: node.voted_for, log: node.log)

## The next node and the effects of one input.
def step(node: Node, input: Input) -> Stepped
  stepped = case input
    Input.Tick(now) -> tick(node.with(now: max(node.now, now)))
    Input.Received(from, message) -> received(node, from, message)
  end

  Stepped(node: stepped.node, effects: saving(node, stepped.node) + stepped.effects)
end

private

def check(config: Config) -> Result[Void]
  if not config.members.include?(config.me)
    error("raft: #{config.me} is not one of the members #{config.members}", kind: Types.ARGUMENT)
  elsif config.members.uniq.size != config.members.size
    error("raft: a member is twice in #{config.members}", kind: Types.ARGUMENT)
  elsif config.heartbeat < 1 or config.heartbeat >= config.election_min or config.election_min > config.election_max
    error(
      "raft: the times must be 0 < heartbeat < election_min <= election_max, not " +
      "#{config.heartbeat}, #{config.election_min}, #{config.election_max}",
      kind: Types.ARGUMENT,
    )
  else
    ok()
  end
end

def verify(config: Config, saved: Saved) -> Result[Void]
  if saved.voted_for.some? and not config.members.include?(saved.voted_for.unwrap!)
    error("raft: the saved vote #{saved.voted_for} is not a member of #{config.members}", kind: Types.CORRUPT)
  elsif saved.term < Log.last_term(saved.log)
    error("raft: the saved term #{saved.term} is below the last term of the log", kind: Types.CORRUPT)
  else
    ok()
  end
end

def max(a: Int, b: Int) -> Int
  if a > b
    a
  else
    b
  end
end

# The term and the vote are saved once per step, with their final values and ahead of every message.
def saving(before: Node, after: Node) -> List[Effect]
  if before.term == after.term and before.voted_for == after.voted_for
    []
  else
    [Effect.SaveVote(after.term, after.voted_for)]
  end
end

def idle(node: Node) -> Stepped = Stepped(node: node, effects: [])

# A new election timeout from now, drawn from the seed of the node.
def arm(node: Node) -> Node
  draw = Rng.between(node.rng, node.config.election_min, node.config.election_max)
  node.with(deadline: node.now + draw.value, rng: draw.state)
end

def majority(node: Node) -> Int = (node.peers.size + 1) / 2 + 1

def tick(node: Node) -> Stepped
  if not due?(node)
    idle(node)
  else
    case node.role
      Role.Leader -> heartbeat(node)
      Role.Follower(_) -> campaign(node)
      Role.Candidate(_) -> campaign(node)
    end
  end
end

def due?(node: Node) -> Bool
  case node.role
    Role.Leader -> node.now >= node.heartbeat_at
    Role.Follower(_) -> node.now >= node.deadline
    Role.Candidate(_) -> node.now >= node.deadline
  end
end

# A new term in which the node asks for the votes of its peers, after voting for itself.
def campaign(node: Node) -> Stepped
  candidate = arm(
    node.with(term: node.term + 1, voted_for: some(node.config.me), role: Role.Candidate([node.config.me])),
  )

  if majority(candidate) <= 1
    lead(candidate)
  else
    request = Rpc.RequestVote(
      term: candidate.term,
      candidate: candidate.config.me,
      last_log_index: Log.last_index(candidate.log),
      last_log_term: Log.last_term(candidate.log),
    )

    Stepped(
      node: candidate,
      effects: candidate.peers.map(->(peer) { Effect.Send(peer, Rpc.Message.Request(request)) }),
    )
  end
end

def lead(node: Node) -> Stepped = heartbeat(node.with(role: Role.Leader))

def heartbeat(node: Node) -> Stepped
  append = Rpc.AppendEntries(
    term: node.term,
    leader: node.config.me,
    prev_index: Log.last_index(node.log),
    prev_term: Log.last_term(node.log),
    entries: [],
    leader_commit: 0,
  )

  Stepped(
    node: node.with(heartbeat_at: node.now + node.config.heartbeat),
    effects: node.peers.map(->(peer) { Effect.Send(peer, Rpc.Message.Append(append)) }),
  )
end

def received(node: Node, from: String, message: Rpc.Message) -> Stepped
  return idle(node) if not node.peers.include?(from)

  term = message_term(message)
  current = catch_up(node, term)

  case message
    Rpc.Message.Request(request) -> vote(current, from, request)
    Rpc.Message.Voted(reply) -> counted(current, from, reply)
    Rpc.Message.Append(append) -> heard(current, from, append)
    Rpc.Message.Appended(_) -> idle(current)
  end
end

def message_term(message: Rpc.Message) -> Int
  case message
    Rpc.Message.Request(request) -> request.term
    Rpc.Message.Voted(reply) -> reply.term
    Rpc.Message.Append(append) -> append.term
    Rpc.Message.Appended(reply) -> reply.term
  end
end

# Figure 2, all servers: a term ahead of ours makes us a follower in it, with no vote there yet. The timer re-arms on
# any higher term on purpose, as etcd and LogCabin do; the pre-vote of P3.3 stops a disruptive server.
def catch_up(node: Node, term: Int) -> Node
  if term > node.term
    arm(node.with(term: term, voted_for: none, role: Role.Follower(none)))
  else
    node
  end
end

# RequestVote receiver (Figure 2, with the election restriction of 5.4.1).
def vote(node: Node, candidate: String, request: Rpc.RequestVote) -> Stepped
  free = node.voted_for == none or node.voted_for == some(candidate)
  granted = request.term == node.term and free and up_to_date?(node.log, request)
  # Granting a vote restarts the timer: the candidate may win, and we should give it time.
  voter = grant(node, candidate, granted)

  reply = Rpc.VoteReply(term: voter.term, granted: granted)
  Stepped(node: voter, effects: [Effect.Send(candidate, Rpc.Message.Voted(reply))])
end

def grant(node: Node, candidate: String, granted: Bool) -> Node
  if granted
    arm(node.with(voted_for: some(candidate)))
  else
    node
  end
end

# The candidate's log is at least as up to date as ours: the later last term wins, and with the same one the
# longer log.
def up_to_date?(log: Log.Log, request: Rpc.RequestVote) -> Bool
  later = request.last_log_term > Log.last_term(log)
  longer = request.last_log_term == Log.last_term(log) and request.last_log_index >= Log.last_index(log)
  later or longer
end

def counted(node: Node, voter: String, reply: Rpc.VoteReply) -> Stepped
  case node.role
    Role.Candidate(votes) if reply.term == node.term and reply.granted and not votes.include?(voter) ->
      won = votes.push(voter)
      candidate = node.with(role: Role.Candidate(won))
      if won.size >= majority(candidate)
        lead(candidate)
      else
        idle(candidate)
      end

    _ -> idle(node)
  end
end

# AppendEntries receiver, only as far as leadership goes: the entries and the reply to a current leader are not
# here yet.
def heard(node: Node, leader: String, append: Rpc.AppendEntries) -> Stepped
  if append.term < node.term
    reply = Rpc.AppendReply(term: node.term, success: false, match_index: 0)
    Stepped(node: node, effects: [Effect.Send(leader, Rpc.Message.Appended(reply))])
  else
    case node.role
      # Two leaders in one term cannot be: the votes of a term go to one candidate.
      Role.Leader -> idle(node)
      Role.Follower(_) -> idle(arm(node.with(role: Role.Follower(some(leader)))))
      Role.Candidate(_) -> idle(arm(node.with(role: Role.Follower(some(leader)))))
    end
  end
end
