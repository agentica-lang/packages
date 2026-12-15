import Prop from "pkg/prop/prop"
import Group from "group"

# The real members on a memory network against a model: random commands, stops of the leader or of a follower and
# restarts, with no fault of the network (the simulator has those). Every acknowledged reply is the sum that a
# single counter gives to the commands acknowledged before it, every member holds a prefix of the acknowledged
# commands at all times, and when every member is back and has caught up, all hold exactly the commands that were
# acknowledged, in order: nothing acknowledged is lost, repeated or applied differently.
#
# The plan has the seed of the election timeouts, so a plan that fails (it is printed, shrunk) gives the same
# timeouts when it is run again, though not the same schedule of the tasks. A run costs a good part of the step
# budget of the file (an election is some hundred steps of the core on each member), so there are few runs.
private

RUNS = 10
# Ticks to wait for a leader: an election of the two that are left takes up to 226 in 20,000 seeds when one of them
# is behind in its log, as it keeps pushing the timer of the other back (until the pre-vote of P3.3).
SLOW = 400
# The numbers of the moves: a command (twice, to have more of them), the stop of the leader, the stop of a follower
# and a restart.
ADD = 0
STOP_LEADER = 2
STOP_FOLLOWER = 3
RESTART = 4

struct Plan
  size: Int
  seed: Int
  moves: List[Prop.Pair[Int, Int]]
end

def plans() -> Prop.Gen[Plan]
  move = Prop.pair(Prop.int(0, 4), Prop.int(1, 9))
  head = Prop.pair(Prop.one_of([3, 1, 5]), Prop.int(0, 100_000))
  Prop.map(Prop.pair(head, Prop.list(move, 8))) do |p|
    Plan(size: p.first.first, seed: p.first.second, moves: p.second)
  end
end

def majority(size: Int) -> Int = size / 2 + 1

# The members that run hold a prefix of what was acknowledged.
def prefixes(group: Group.Group, acked: List[Int]) -> Result[Void]
  for name in Group.running(group)
    numbers = try Group.numbers(group, name)
    try Test.assert(numbers == acked.take(numbers.size), "#{name} applied #{numbers}, and #{acked} was acknowledged")
  end

  ok()
end

# A command to the leader, and its reply against the model.
def add(group: Group.Group, acked: List[Int], number: Int) -> Result[List[Int]]
  leader = try Group.elect(group, SLOW)
  total = try Group.add(group, leader, number)
  next = acked.push(number)
  try Test.eq(total, next.sum)
  try prefixes(group, next)
  ok(next)
end

def stop_one(group: Group.Group, leader: Bool) -> Result[Group.Group]
  return ok(group) if Group.running(group).size <= majority(group.names.size)

  head = try Group.elect(group, SLOW)
  names = Group.running(group).select(->(name) { (name == head) == leader })
  if names.empty?
    ok(group)
  else
    Group.kill(group, names[0])
  end
end

def restart(group: Group.Group) -> Result[Group.Group]
  down = group.names.select(->(name) { not group.members.has_key?(name) })
  if down.empty?
    ok(group)
  else
    Group.boot(group, down[0])
  end
end

def play(plan: Plan) -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(plan.size, seed: some(plan.seed))
  acked: List[Int] = []
  for move in plan.moves
    if move.first <= 1
      acked = try add(group, acked, move.second)
    elsif move.first == STOP_LEADER
      group = try stop_one(group, true)
    elsif move.first == STOP_FOLLOWER
      group = try stop_one(group, false)
    else
      group = try restart(group)
    end
  end

  for name in group.names
    if not group.members.has_key?(name)
      group = try Group.boot(group, name)
    end
  end

  try Group.elect(group, SLOW)
  try Group.converge(group, acked.size)
  for name in group.names
    try Test.eq(try Group.numbers(group, name), acked)
  end

  try Group.finish(group)
  Test.eq(Task.pending_count(), before)
end

def test_the_members_keep_every_acknowledged_command_through_stops_and_restarts() -> Result[Void]
  Prop.check(plans(), Prop.Config(runs: RUNS)) do |plan|
    try play(plan)
    ok()
  end
end
