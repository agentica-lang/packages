import Prop from "pkg/prop/prop"
import Log from "../src/core/log"
import Types from "../src/types"

# The log rules of the paper (5.3, Figure 2) against a model written the other way: a plain list of entries, walked
# by position, where the code under test finds the first new entry from the front.
struct Case
  leader: List[Types.Entry]
  follower: List[Types.Entry]
  prev: Int
  count: Int
end

private

def must(condition: Bool, text: String) -> Result[Void]
  return ok() if condition

  error(text)
end

# The data of an entry is a function of its index and term, so two entries with the same index and term are equal,
# as Log Matching says they are.
def entry(index: Int, term: Int) -> Types.Entry
  kind = case term % 3
    0 -> Types.EntryKind.Command
    1 -> Types.EntryKind.Noop
    _ -> Types.EntryKind.Config
  end

  Types.Entry(index: index, term: term, kind: kind, data: Bytes.from_list([index, term]).unwrap!)
end

def entries(terms: List[Int], first: Int = 1) -> List[Types.Entry]
  (0...terms.size).map(->(k) { entry(first + k, terms[k]) })
end

def show(list: List[Types.Entry]) -> String = list.map(->(e) { "#{e.index}:#{e.term}:#{e.data.to_a}" }).join(" ")

def same(actual: List[Types.Entry], expected: List[Types.Entry]) -> Result[Void]
  must(show(actual) == show(expected), "expected [#{show(expected)}], got [#{show(actual)}]")
end

def terms() -> Prop.Gen[List[Int]] = Prop.map(Prop.list(Prop.int(1, 4), 8), ->(xs) { xs.sort })

# A leader log, and a follower that agrees with it up to some index and then has other entries of its own.
def cases() -> Prop.Gen[Case]
  shape = Prop.pair(
    terms(),
    Prop.pair(Prop.int(0, 8), Prop.pair(Prop.list(Prop.int(1, 5), 6), Prop.pair(Prop.int(0, 8), Prop.int(0, 8)))),
  )

  Prop.map_shown(shape, &show_case) do |s|
    leader = entries(s.first)
    agreed = s.second.first.clamp(0, leader.size)
    follower = leader.take(agreed) + entries(s.second.second.first, agreed + 1)
    Case(
      leader: leader,
      follower: follower,
      prev: s.second.second.second.first.clamp(0, leader.size),
      count: s.second.second.second.second,
    )
  end
end

def show_case(c: Case) -> String
  "leader [#{show(c.leader)}] follower [#{show(c.follower)}] prev #{c.prev} count #{c.count}"
end

def log_of(list: List[Types.Entry]) -> Log.Log = Log.append(Log.empty(), list)

def term_before(list: List[Types.Entry], index: Int) -> Int
  if index == 0
    0
  else
    list[index - 1].term
  end
end

# Figure 2, receiver implementation of AppendEntries, by position.
def model(
  follower: List[Types.Entry],
  prev: Int,
  prev_term: Int,
  sent: List[Types.Entry],
) -> Optional[List[Types.Entry]]
  return none if prev > follower.size or term_before(follower, prev) != prev_term

  log = follower
  settled = false
  for k in 0...sent.size
    next if settled

    pos = prev + k
    if pos >= log.size or log[pos].term != sent[k].term
      log = log.take(pos) + sent.drop(k)
      settled = true
    end
  end

  some(log)
end

def test_accept_agrees_with_the_model_and_reports_what_it_changed() -> Result[Void]
  Prop.check(cases(), Prop.Config(runs: 300)) do |c|
    sent = c.leader.drop(c.prev).take(c.count)
    prev_term = term_before(c.leader, c.prev)
    want = model(c.follower, c.prev, prev_term, sent)
    got = Log.accept(log_of(c.follower), c.prev, prev_term, sent)
    case got
      none -> Prop.eq(want.some?, false)
      some(merge) ->
        try same(Log.to_list(merge.log), want.unwrap!)
        kept = merge.truncated_after.unwrap_or(c.follower.size)
        try same(Log.to_list(merge.log), c.follower.take(kept) + merge.added)
        must(merge.truncated_after.unwrap_or(0) <= c.follower.size, "truncated past the end")
    end
  end
end

def test_an_accepted_append_leaves_the_leaders_entries_in_the_log() -> Result[Void]
  Prop.check(cases(), Prop.Config(runs: 300)) do |c|
    try Prop.assume(c.follower.take(c.prev) == c.leader.take(c.prev))
    sent = c.leader.drop(c.prev).take(c.count)
    merge = Log.accept(log_of(c.follower), c.prev, term_before(c.leader, c.prev), sent).unwrap!
    upto = c.prev + sent.size
    try same(Log.to_list(merge.log).take(upto), c.leader.take(upto))
    must(Log.last_index(merge.log) >= upto, "the log is shorter than what was sent")
  end
end

def test_a_repeated_or_late_append_changes_nothing() -> Result[Void]
  Prop.check(cases(), Prop.Config(runs: 300)) do |c|
    try Prop.assume(c.follower.take(c.prev) == c.leader.take(c.prev))
    prev_term = term_before(c.leader, c.prev)
    sent = c.leader.drop(c.prev).take(c.count)
    first = Log.accept(log_of(c.follower), c.prev, prev_term, sent).unwrap!
    again = Log.accept(first.log, c.prev, prev_term, sent).unwrap!
    try same(Log.to_list(again.log), Log.to_list(first.log))
    try must(again.truncated_after == none and again.added.empty?, "the repeat changed the log")
    late = Log.accept(first.log, c.prev, prev_term, sent.take(sent.size / 2)).unwrap!
    same(Log.to_list(late.log), Log.to_list(first.log))
  end
end

def test_a_conflicting_entry_is_deleted_with_all_that_follow() -> Result[Void]
  # The follower has terms 1 1 2 2 2; the leader says index 3 is term 3.
  log = log_of(entries([1, 1, 2, 2, 2]))
  merge = Log.accept(log, 2, 1, entries([3, 3], 3)).unwrap!
  try same(Log.to_list(merge.log), entries([1, 1, 3, 3]))
  try Prop.eq(merge.truncated_after, some(2))
  same(merge.added, entries([3, 3], 3))
end

def test_the_consistency_check_refuses_a_gap_a_wrong_term_and_a_bad_batch() -> Result[Void]
  log = log_of(entries([1, 1, 2]))
  try Prop.eq(Log.matches?(log, 0, 0), true)
  try Prop.eq(Log.matches?(log, 3, 2), true)
  try Prop.eq(Log.matches?(log, 3, 1), false)
  try Prop.eq(Log.matches?(log, 4, 2), false)
  try Prop.eq(Log.accept(log, 4, 2, entries([2], 5)).some?, false)
  try Prop.eq(Log.accept(log, 3, 1, entries([2], 4)).some?, false)
  try Prop.eq(Log.accept(log, 3, 2, entries([2], 5)).some?, false)
  Prop.eq(Log.accept(log, 1, 1, entries([1, 1], 2) + entries([3], 5)).some?, false)
end

def test_the_leader_appends_after_its_last_entry() -> Result[Void]
  log = Log.add(
    Log.add(Log.empty(), 1, Types.EntryKind.Noop, Bytes.from_list([]).unwrap!),
    2,
    Types.EntryKind.Command,
    Bytes.from_list([]).unwrap!,
  )

  try Prop.eq(Log.last_index(log), 2)
  try Prop.eq(Log.last_term(log), 2)
  try Prop.eq(Log.term_at(log, 1), some(1))
  try Prop.eq(Log.term_at(log, 3), none)
  try Prop.eq(Log.last_term(Log.empty()), 0)
  Prop.eq(Log.from(log, 2).map(->(e) { e.index }), [2])
end

def test_entries_and_the_last_term_are_read_by_index() -> Result[Void]
  log = log_of(entries([1, 1, 3]))
  try Prop.eq(Log.entry_at(log, 3).map(->(e) { e.term }), some(3))
  try Prop.eq(Log.entry_at(log, 0).some?, false)
  try Prop.eq(Log.entry_at(log, 4).some?, false)
  try Prop.eq(Log.last_term(log), 3)
  Prop.eq(Log.last_term(log_of([])), 0)
end

# The term that a log with a snapshot at `base` can tell: the ones that it replaced are gone.
def visible(whole: Log.Log, base: Int, index: Int) -> Optional[Int]
  if index < base
    none
  else
    Log.term_at(whole, index)
  end
end

def agreed(c: Case) -> Int
  held = (0...c.follower.size).take_while(->(k) { k < c.leader.size and c.follower[k] == c.leader[k] })
  held.size
end

# A snapshot replaces entries that were committed, which the leader and the follower agree on.
def test_a_log_after_a_snapshot_answers_as_the_whole_log_does_above_its_base() -> Result[Void]
  Prop.check(Prop.pair(cases(), Prop.int(0, 8)), Prop.Config(runs: 300)) do |p|
    c = p.first
    base = p.second.clamp(0, agreed(c))
    whole = log_of(c.follower)
    cut = Log.compact(whole, base, term_before(c.follower, base))
    try Prop.eq(Log.last_index(cut), Log.last_index(whole))
    try Prop.eq(Log.base_index(cut), base)
    for index in 0..(c.follower.size + 1)
      try Prop.eq(Log.term_at(cut, index), visible(whole, base, index))
    end

    try same(Log.from(cut, 1), c.follower.drop(base))
    sent = c.leader.drop(c.prev).take(c.count)
    prev_term = term_before(c.leader, c.prev)
    a = Log.accept(whole, c.prev, prev_term, sent)
    b = Log.accept(cut, c.prev, prev_term, sent)
    try Prop.eq(a.some?, b.some?)
    if a.some?
      try same(Log.from(b.unwrap!.log, base + 1), Log.from(a.unwrap!.log, base + 1))
      try Prop.eq(b.unwrap!.truncated_after, a.unwrap!.truncated_after)
      try Prop.eq(Log.last_index(b.unwrap!.log), Log.last_index(a.unwrap!.log))
    end

    ok()
  end
end

def test_a_log_that_starts_after_a_snapshot_has_its_base_for_an_empty_prefix() -> Result[Void]
  log = Log.append(Log.based(5, 2), entries([2, 3], 6))
  try Prop.eq(Log.last_index(log), 7)
  try Prop.eq(Log.term_at(log, 5), some(2))
  try Prop.eq(Log.term_at(log, 4), none)
  try Prop.eq(Log.term_at(log, 0), none)
  try Prop.eq(Log.entry_at(log, 5).some?, false)
  try Prop.eq(Log.last_term(Log.based(5, 2)), 2)
  try Prop.eq(Log.last_index(Log.truncate_after(log, 3)), 5)
  try Prop.eq(Log.last_index(Log.truncate_after(log, 6)), 6)
  # The entries that the snapshot covers are skipped, and the ones after it taken.
  merge = Log.accept(log, 3, 1, entries([1, 2], 4) + entries([2, 4], 6)).unwrap!
  try Prop.eq(merge.truncated_after, some(6))
  try same(merge.added, entries([4], 7))
  same(Log.to_list(merge.log), entries([2, 4], 6))
end
