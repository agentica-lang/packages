## The states of the model of `model_test.agc`: the logs that single-server membership changes can leave on a few
## nodes, and which nodes live. A branch A of term 1 holds the changes of one leader (each after the one before it was
## committed); a branch B of term 2 leaves it at `fork`, as a leader that the old one never reached would write it. A
## node holds a prefix of A, or a prefix of B past the fork. `judge` says from the rules of Raft, with no function of
## the core, whether a live node could win.
##
## The bounds of the model: two terms and one fork, two changes in A and one in B, no snapshots, members added as
## `Promotable` and made voters by a second change (no direct `Voter`, no demotion), and a member added again once, with
## a new uid: a node of new data is always one that was added again, with a disk that holds a prefix of the log or
## none. Every voter that could have voted for the leader of a term did (`votes`: those of the options for A, those of
## the list at the fork that hold no more of A than the fork for B), so a node that refused stays at the term of its
## last entry (0 for an empty log), with no state where it has the newer term and no vote. Terms do not enter `judge`:
## they change how long an election takes, not who can win. What it finds holds within these bounds.

import Invariants from "invariants"
import Members from "../src/core/members"
import Types from "../src/types"

NAMES = ["n0", "n1", "n2", "n3", "n4"]
INITIAL = 3

## `Add` makes a member a `Promotable`, `Readd` does so for a name that was removed, with the uid of a wiped disk.
enum Kind
  Add
  Promote
  Remove
  Readd
end

struct Op
  kind: Kind
  node: Int
end

## The entries of a log of one term, the changes in them, and the members after each prefix (index 0 is the options).
struct Branch
  ops: List[Op]
  entries: List[Types.Entry]
  lists: List[List[Types.Member]]
end

struct Shape
  a: Branch
  b: Optional[Branch]
  fork: Int
end

## A node's log: a prefix of A, or of B, its last term and the members that it gives; `wipes` is how many times its data
## was lost, so the uid that it has (a record that names another uid is of another node).
struct Hold
  on_b: Bool
  len: Int
  term: Int
  members: List[Types.Member]
  changed: Bool
  wipes: Int
end

## A shape, what each node holds and who lives.
struct State
  shape: Shape
  holds: List[Hold]
  live: List[Int]
end

## The term that a node voted in, and the leader that it voted for.
struct Vote
  term: Int
  leader: Int
end

## `Winners` are the live nodes that could win. `Blocked` says that none can, and that the longest live log holds a change
## that no commit of the state covers, with a majority of live voters in the list before it: the change raised the
## majority that the log needs. `Unexplained` is none can for any other reason.
enum Verdict
  Winners(List[Int])
  Blocked
  Unexplained
end

## Every shape of at most `depth_a` changes in A and `depth_b` in B, on `size` nodes.
def shapes(size: Int, depth_a: Int, depth_b: Int) -> List[Shape]
  out: List[Shape] = []
  start = Branch(ops: [], entries: [noop(1, 1)], lists: [initial(), initial()])
  for a in grown(start, 1, depth_a, size)
    out = out.push(Shape(a: a, b: none, fork: 0))
    for fork in 1...(a.entries.size + 1)
      base = Branch(
        ops: a.ops.take(fork - 1),
        entries: a.entries.take(fork) + [noop(fork + 1, 2)],
        lists: a.lists.take(fork + 1) + [a.lists[fork]],
      )

      for b in grown(base, 2, depth_b, size)
        out = out.push(Shape(a: a, b: some(b), fork: fork))
      end
    end
  end

  out
end

## What each node may hold: every vector of holds for the shape that is valid, or `sample` of them (0: all) picked by a
## generator that `seed` starts, when there are too many.
def vectors(s: Shape, size: Int, sample: Int, seed: Int) -> List[List[Hold]]
  options = (0...size).map(->(k) { holds_of(s, k) })
  picked = case sample
    0 -> products(options)
    _ -> sampled(options, sample, seed)
  end

  picked.select(->(holds) { valid?(s, holds) })
end

## The sets of live nodes that some commit of the shape can rest on (`rests?`).
def lives(s: Shape, holds: List[Hold], size: Int) -> List[List[Int]]
  out: List[List[Int]] = []
  for mask in 1...1.shift_left(size)
    live = (0...size).select(->(k) { mask.shift_right(k).bit_and(1) == 1 })
    if commit_range(s).any?(->(c) { rests?(s, holds, live, c) })
      out = out.push(live)
    end
  end

  out
end

## A node wins if the live voters of its own latest list whose logs are not ahead of its log are a majority of that list
## (Figure 2 and thesis 4.2.2): a node that is no voter of its own list counts no vote of its own, and may win with
## those of others. When none does, the state must be of the limit: the longest log holds a change that no commit of
## the state covers, and with the list as it was before that change somebody would win.
def judge(s: Shape, holds: List[Hold], live: List[Int]) -> Verdict
  winners = live.select(->(x) { wins?(holds, live, x) })
  return Verdict.Winners(winners) if not winners.empty?

  if cured?(s, holds, live)
    Verdict.Blocked
  else
    Verdict.Unexplained
  end
end

## The votes that a disk keeps: every voter of the options that did not lose its data voted for the leader of A in term
## 1, and the voters of the list at the fork that did not lose it or hold more of A than the fork voted for the leader of
## B in term 2, so no other node can win either term.
def votes(s: Shape, holds: List[Hold]) -> List[Optional[Vote]]
  leader_a = holds.find_index(->(h) { not h.on_b and h.len == s.a.entries.size }).unwrap!
  first = (0...holds.size).map(
    ->(k) { vote_if(k < INITIAL and holds[k].wipes == 0 and holds[k].term <= 1, 1, leader_a, none) },
  )

  case s.b
    some(b) ->
      leader_b = holds.find_index(->(h) { h.on_b and h.len == b.entries.size }).unwrap!
      electors = voters_of(s.a.lists[s.fork]).map(->(m) { index_of(m.name) })
      (0...holds.size).map(
        ->(k) {
          second = electors.include?(k) and holds[k].wipes == 0 and (holds[k].on_b or holds[k].len <= s.fork)
          vote_if(second, 2, leader_b, first[k])
        },
      )

    none -> first
  end
end

## The leader of each term that `votes` has.
def leaders(votes: List[Optional[Vote]]) -> Map[Int, String]
  votes.reduce(
    {},
    ->(out, vote) {
      case vote
        some(v) -> out.put(v.term, NAMES[v.leader])
        none -> out
      end
    },
  )
end

## The entries that every state of the shape has committed: those that were before the last change that a leader took.
def committed(s: Shape) -> List[Types.Entry]
  low = commit_range(s)[0]
  branch_at(s, low).entries.take(low)
end

## The indexes of the voters that committed each of them: those of the members at that index.
def quorums(s: Shape) -> Map[Int, List[Int]]
  out: Map[Int, List[Int]] = {}
  for entry in committed(s)
    members = branch_at(s, entry.index).lists[entry.index]
    out = out.put(entry.index, voters_of(members).map(->(m) { index_of(m.name) }))
  end

  out
end

def entries_of(s: Shape, hold: Hold) -> List[Types.Entry]
  branch = s.a
  if hold.on_b
    branch = s.b.unwrap!
  end

  branch.entries.take(hold.len)
end

def describe(s: Shape, holds: List[Hold], live: List[Int]) -> String
  held = holds.map(->(h) { hold_text(h) }).join(",")
  "#{label(s)} holds=#{held} live=#{live.map(->(k) { "#{k}" }).join(",")}"
end

## What a shape is: its changes in A, where B leaves it and the changes of B.
def label(s: Shape) -> String
  b = case s.b
    some(branch) -> text(branch.ops.drop(s.fork - 1))
    none -> "-"
  end

  "A[#{text(s.a.ops)}] fork=#{s.fork} B[#{b}]"
end

## The state that `describe` wrote, found among the shapes of those depths.
def parsed(text: String, depth_a: Int, depth_b: Int) -> Optional[State]
  parts = text.split(" holds=")
  tail = parts[1].split(" live=")
  held = tail[0].split(",")
  found = shapes(held.size, depth_a, depth_b).select(->(s) { label(s) == parts[0] })
  return none if found.empty?

  s = found[0]
  some(State(shape: s, holds: held.map(->(h) { parsed_hold(s, h) }), live: tail[1].split(",").map(->(k) { k.to_i! })))
end

private

def initial() -> List[Types.Member] = Types.voters(NAMES.take(INITIAL))

def vote_if(cast: Bool, term: Int, leader: Int, other: Optional[Vote]) -> Optional[Vote]
  if cast
    some(Vote(term: term, leader: leader))
  else
    other
  end
end

def noop(index: Int, term: Int) -> Types.Entry
  Types.Entry(index: index, term: term, kind: Types.EntryKind.Noop, data: Bytes.from_list([]).unwrap!)
end

def parsed_hold(s: Shape, text: String) -> Hold
  wiped = text.end_with?("w")
  digits = text.slice(1, text.length - 1)
  if wiped
    digits = text.slice(1, text.length - 2)
  end

  branch = s.a
  if text.start_with?("b")
    branch = s.b.unwrap!
  end

  hold_of(branch, text.start_with?("b"), digits.to_i!, wiped)
end

def hold_text(h: Hold) -> String
  text = "a#{h.len}"
  if h.on_b
    text = "b#{h.len}"
  end

  if h.wipes > 0
    text = "#{text}w"
  end

  text
end

def index_of(name: String) -> Int = NAMES.find_index(->(each) { each == name }).unwrap!

def text(ops: List[Op]) -> String = ops.map(->(op) { "#{op.kind}:#{op.node}" }).join(",")

def promotable(node: Int, index: Int, wipes: Int) -> Types.Member
  Types.Member(
    name: NAMES[node],
    membership: Types.Membership.Promotable,
    target: some(index),
    uid: Invariants.uid_of(node, wipes),
  )
end

def promoted_if(m: Types.Member, node: Int) -> Types.Member
  if m.name == NAMES[node]
    m.with(membership: Types.Membership.Voter)
  else
    m
  end
end

# The members that node `k` knows: a node that was never in the group and holds no change has none, as one that is
# joining, and it asks for no votes.
def listed(holds: List[Hold], k: Int) -> List[Types.Member]
  if k >= INITIAL and not holds[k].changed
    []
  else
    holds[k].members
  end
end

# Read from the record, as `Invariants.voter_named?` does, and not with the helper of the types.
def voters_of(members: List[Types.Member]) -> List[Types.Member]
  members.select(->(m) { m.membership == Types.Membership.Voter })
end

# Whether the longest live log holds a change above every commit index that the state rests on (`lives`), so it is not
# committed as far as the state says, and somebody wins when that node has the list as it was before its first one.
def cured?(s: Shape, holds: List[Hold], live: List[Int]) -> Bool
  longest = live.reduce(live[0], ->(best, x) { newer(holds, best, x) })
  branch = s.a
  if holds[longest].on_b
    branch = s.b.unwrap!
  end

  top = commit_range(s).select(->(c) { rests?(s, holds, live, c) }).max.unwrap_or(0)
  open = branch.entries.take(holds[longest].len).select(->(e) { e.kind == Types.EntryKind.Config and e.index > top })
  return false if open.empty?

  before = holds.set(longest, holds[longest].with(members: branch.lists[open[0].index - 1]))
  live.any?(->(x) { wins?(before, live, x) })
end

def newer(holds: List[Hold], best: Int, x: Int) -> Int
  if later?(holds[x], holds[best])
    x
  else
    best
  end
end

# The members after one change, or none when it is not one that a leader takes: a removal never takes the last voter,
# and a name is added again once, as the uid of the new data is the same for every time.
def changed(members: List[Types.Member], op: Op, index: Int, ops: List[Op]) -> Optional[List[Types.Member]]
  current = members.select(->(m) { m.name == NAMES[op.node] })
  gone = ops.any?(->(o) { o.kind == Kind.Remove and o.node == op.node })
  again = ops.any?(->(o) { o.kind == Kind.Readd and o.node == op.node })
  rest = members.select(->(m) { m.name != NAMES[op.node] })
  case op.kind
    Kind.Add if current.empty? and not gone -> some(members + [promotable(op.node, index, 0)])
    Kind.Readd if current.empty? and gone and not again -> some(members + [promotable(op.node, index, 1)])
    Kind.Remove if not current.empty? and not voters_of(rest).empty? -> some(rest)
    Kind.Promote if not current.empty? and current[0].membership == Types.Membership.Promotable ->
      some(members.map(->(m) { promoted_if(m, op.node) }))

    _ -> none
  end
end

# The branch and the branches that `depth` more changes make of it, each change an entry of `term`.
def grown(base: Branch, term: Int, depth: Int, size: Int) -> List[Branch]
  out = [base]
  return out if depth == 0

  index = base.entries.size + 1
  for node in 0...size
    for kind in Kind.values
      op = Op(kind: kind, node: node)
      members = changed(base.lists.last, op, index, base.ops)
      if members.some?
        entry = Types.Entry(
          index: index,
          term: term,
          kind: Types.EntryKind.Config,
          data: Members.data(members.unwrap!).unwrap!,
        )

        next_base = Branch(
          ops: base.ops.push(op),
          entries: base.entries.push(entry),
          lists: base.lists.push(members.unwrap!),
        )

        out = out + grown(next_base, term, depth - 1, size)
      end
    end
  end

  out
end

def hold_of(branch: Branch, on_b: Bool, len: Int, wiped: Bool) -> Hold
  term = 0
  if len > 0
    term = branch.entries[len - 1].term
  end

  changes = branch.entries.take(len).select(->(e) { e.kind == Types.EntryKind.Config })
  wipes = 0
  if wiped
    wipes = 1
  end

  Hold(on_b: on_b, len: len, term: term, members: branch.lists[len], changed: not changes.empty?, wipes: wipes)
end

# What node `k` may hold: a leader sends the log to the members of its list, and to one that a change removes up to
# that change, so a node never holds an entry that the list at it and the list before it both leave out. A log that has
# the change that adds `k` again is the log of a node of the new data, and so is an empty log when the shape adds `k`
# again: a disk that was wiped, which no node of the group has heard yet.
def holds_of(s: Shape, k: Int) -> List[Hold]
  out = prefixes(s.a, false, 0, k)
  case s.b
    some(b) -> out = out + prefixes(b, true, s.fork + 1, k)
    none -> out = out
  end

  ops = s.a.ops + s.b.map(->(b) { b.ops }).unwrap_or([])
  if ops.any?(->(op) { op.kind == Kind.Readd and op.node == k })
    out = out.push(hold_of(s.a, false, 0, true))
  end

  out
end

def prefixes(branch: Branch, on_b: Bool, first: Int, k: Int) -> List[Hold]
  lengths = (first...(branch.entries.size + 1)).select(->(len) { len == 0 or sent?(branch, len, k) })
  lengths.map(->(len) { hold_of(branch, on_b, len, readded?(branch, len, k)) })
end

def sent?(branch: Branch, len: Int, k: Int) -> Bool
  branch.lists[len].any?(->(m) { m.name == NAMES[k] }) or branch.lists[len - 1].any?(->(m) { m.name == NAMES[k] })
end

# Whether the prefix holds the change that adds `k` again, whatever came after it.
def readded?(branch: Branch, len: Int, k: Int) -> Bool
  (
    branch.lists
      .take(len + 1)
      .any?(->(members) { members.any?(->(m) { m.name == NAMES[k] and m.uid == Invariants.uid_of(k, 1) }) })
  )
end

def products(options: List[List[Hold]]) -> List[List[Hold]]
  return [[]] if options.empty?

  rest = products(options.drop(1))
  out: List[List[Hold]] = []
  for hold in options[0]
    for tail in rest
      out = out.push([hold] + tail)
    end
  end

  out
end

# A linear congruential generator: the same sample for the same seed on every run.
def sampled(options: List[List[Hold]], count: Int, seed: Int) -> List[List[Hold]]
  x = seed
  out: List[List[Hold]] = []
  for _ in 0...count
    one: List[Hold] = []
    for each in options
      x = (x * 1_103_515_245 + 12_345) % 2_147_483_648
      one = one.push(each[(x / 65_536) % each.size])
    end

    out = out.push(one)
  end

  out
end

def majority(n: Int) -> Int = n / 2 + 1

# Whether the record names the data of the node that holds `h`: a record with no uid names any.
def named?(holds: List[Hold], m: Types.Member) -> Bool
  m.uid.empty? or m.uid == Invariants.uid_of(index_of(m.name), holds[index_of(m.name)].wipes)
end

# The node of a record lives and has its data: a node of other data is not the member, and its vote counts for nothing.
def up?(holds: List[Hold], live: List[Int], m: Types.Member) -> Bool
  live.include?(index_of(m.name)) and named?(holds, m)
end

def majority_of(voters: List[Types.Member], holds: List[Hold], live: List[Int]) -> Bool
  voters.select(->(m) { up?(holds, live, m) }).size >= majority(voters.size)
end

# Whether the log of `a` is more up to date than the log of `b` (Raft, 5.4.1).
def later?(a: Hold, b: Hold) -> Bool = a.term > b.term or (a.term == b.term and a.len > b.len)

def wins?(holds: List[Hold], live: List[Int], x: Int) -> Bool
  voters = voters_of(listed(holds, x))
  granting = voters.select(->(m) { up?(holds, live, m) and not later?(holds[index_of(m.name)], holds[x]) })

  granting.size >= majority(voters.size)
end

# What a set of holds must be for the shape to have happened: the leader of A had its whole log somewhere, and so did
# the leader of B, which was elected by a majority of the voters of the list at the fork that did not hold more of A
# than the fork.
def valid?(s: Shape, holds: List[Hold]) -> Bool
  return false if commit_range(s).empty? or not held_through?(s, holds, commit_range(s)[0])
  return false if not holds.any?(->(h) { not h.on_b and h.len == s.a.entries.size })

  case s.b
    some(b) ->
      voters = voters_of(s.a.lists[s.fork])
      fresh = voters.select(
        ->(m) {
          h = holds[index_of(m.name)]
          h.on_b or h.len <= s.fork
        },
      )

      holds.any?(->(h) { h.on_b and h.len == b.entries.size }) and fresh.size >= majority(voters.size)

    none -> true
  end
end

def branch_at(s: Shape, c: Int) -> Branch
  case s.b
    some(b) if c > s.fork -> b
    _ -> s.a
  end
end

# The indexes that may be committed: the entry before a change was committed when the change was taken, and a branch
# that leaves A below an index that A's leader had committed is not one.
def commit_range(s: Shape) -> List[Int]
  low = s.a.ops.size
  case s.b
    none -> span(low, s.a.entries.size)
    some(_) if low > s.fork -> []
    some(b) if b.ops.size >= s.fork -> span(b.ops.size + 1, b.entries.size)
    some(b) -> span(low, b.entries.size)
  end
end

def span(low: Int, high: Int) -> List[Int] = (low...(high + 1)).map(->(x) { x })

# Whether the state can have `c` as its commit: every entry up to it is held by a majority of its list, and a
# majority of the voters of the list at `c` live.
def rests?(s: Shape, holds: List[Hold], live: List[Int], c: Int) -> Bool
  held_through?(s, holds, c) and majority_of(voters_of(branch_at(s, c).lists[c]), holds, live)
end

# Whether every entry up to `c` is held by a majority of the voters of the list at its own index: it was committed.
def held_through?(s: Shape, holds: List[Hold], c: Int) -> Bool = (1...(c + 1)).all?(->(k) { survives?(s, holds, k) })

# Whether the voters of the list at `c` that hold the entry `c` of the branch that has it are a majority of them.
def survives?(s: Shape, holds: List[Hold], c: Int) -> Bool
  voters = voters_of(branch_at(s, c).lists[c])
  holding = voters.select(
    ->(m) {
      h = holds[index_of(m.name)]
      named?(holds, m) and h.len >= c and (c <= s.fork or h.on_b == s.b.some?)
    },
  )

  holding.size >= majority(voters.size)
end
