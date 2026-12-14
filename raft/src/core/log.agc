## The log of one member, in memory, with the rules of section 5.3 of the Raft paper. Pure: values in, values out.
##
## Indexes start at 1, as in the paper. Index 0 is the empty prefix that precedes the first entry, and its term is 0, so
## `prev_index: 0, prev_term: 0` always matches. Only this module knows how the entries are
## kept (today dense, the entry at index i at position i - 1): the rest reads with the functions below and writes with
## `append` and `truncate_after`.

import Types from "../types"

struct Log
  private

  base_index: Int
  base_term: Int
  entries: List[Types.Entry]
end

## What `accept` did to the log of a follower: the log after it, the last index that was kept when conflicting entries
## were deleted (none when nothing was), and the entries that were new, in the order to write them.
struct Merge
  log: Log
  truncated_after: Optional[Int]
  added: List[Types.Entry]
end

def empty() -> Log = Log(base_index: 0, base_term: 0, entries: [])

## A log with no entries that starts after a snapshot: `index` and `term` are those of its last entry.
def based(index: Int, term: Int) -> Log = Log(base_index: index, base_term: term, entries: [])

## The last index that a snapshot holds in place of entries (0 with no snapshot): the log has no entry at or below it.
def base_index(log: Log) -> Int = log.base_index

def base_term(log: Log) -> Int = log.base_term

## The entries that the log holds, in order of index: those after the base.
def to_list(log: Log) -> List[Types.Entry] = log.entries

## The entries of one `kind`, in order of index.
def of_kind(log: Log, kind: Types.EntryKind) -> List[Types.Entry]
  log.entries.select(->(entry) { entry.kind == kind })
end

def last_index(log: Log) -> Int = log.base_index + log.entries.size

def last_term(log: Log) -> Int = term_at(log, last_index(log)).unwrap_or(0)

## The term of the entry at `index`, the term of the base at the base (0 and 0 with no snapshot), and none for an index
## that a snapshot replaced or that is past the end of the log.
def term_at(log: Log, index: Int) -> Optional[Int]
  if index == log.base_index
    some(log.base_term)
  elsif index < log.base_index or index > last_index(log)
    none
  else
    some(log.entries[index - log.base_index - 1].term)
  end
end

def entry_at(log: Log, index: Int) -> Optional[Types.Entry]
  if index <= log.base_index or index > last_index(log)
    none
  else
    some(log.entries[index - log.base_index - 1])
  end
end

## The entries from `index` on, for the leader to send to a follower.
def from(log: Log, index: Int) -> List[Types.Entry]
  log.entries.drop(index.clamp(log.base_index + 1, last_index(log) + 1) - log.base_index - 1)
end

## The leader's own append: a new entry after the last one.
def add(log: Log, term: Int, kind: Types.EntryKind, data: Bytes) -> Log
  entry = Types.Entry(index: last_index(log) + 1, term: term, kind: kind, data: data)
  append(log, [entry])
end

## The log with `entries` after its last one. They must carry the indexes that follow.
def append(log: Log, entries: List[Types.Entry]) -> Log = log.with(entries: log.entries + entries)

## The log without the entries after `index`, and never without the base.
def truncate_after(log: Log, index: Int) -> Log
  log.with(entries: log.entries.take((index - log.base_index).clamp(0, log.entries.size)))
end

## The log after a snapshot at `index` and `term`, whose entry is in the log with that term: the entries up to it are
## dropped and the ones after it are kept. An `index` at or below the base changes nothing.
def compact(log: Log, index: Int, term: Int) -> Log
  if index <= log.base_index
    log
  else
    Log(base_index: index, base_term: term, entries: log.entries.drop(index - log.base_index))
  end
end

## The consistency check of AppendEntries: the log has an entry at `prev_index` whose term is `prev_term`.
def matches?(log: Log, prev_index: Int, prev_term: Int) -> Bool = term_at(log, prev_index) == some(prev_term)

## The receiver of AppendEntries (Figure 2): none when the consistency check fails, or when the entries are not the
## consecutive indexes after `prev_index` (a peer that does not follow the protocol). Otherwise an entry that
## conflicts with a new one (the same index, another term) is deleted with all that follow, and the entries that are not
## in the log yet are appended. The entries already in the log are left as they are, so a late or repeated message
## never shortens the log.
##
## This is the rule of the log alone. The member that calls it (P1.2, P1.3) first checks the term of the message, and
## never deletes at or below its commit index.
def accept(log: Log, prev_index: Int, prev_term: Int, entries: List[Types.Entry]) -> Optional[Merge]
  if not consecutive?(prev_index, entries)
    none
  elsif prev_index < log.base_index
    # What a snapshot replaced was committed, so the entries of the message that it covers are in the log already.
    follow(log, log.base_index, log.base_term, entries.drop_while(->(entry) { entry.index <= log.base_index }))
  else
    follow(log, prev_index, prev_term, entries)
  end
end

def consecutive?(prev_index: Int, entries: List[Types.Entry]) -> Bool
  (1..entries.size).all?(->(k) { entries[k - 1].index == prev_index + k })
end

private

def follow(log: Log, prev_index: Int, prev_term: Int, entries: List[Types.Entry]) -> Optional[Merge]
  if not matches?(log, prev_index, prev_term)
    none
  else
    fresh = entries.drop_while(->(entry) { term_at(log, entry.index) == some(entry.term) })
    if not fresh.empty? and fresh[0].index <= last_index(log)
      cut = fresh[0].index - 1
      some(Merge(log: append(truncate_after(log, cut), fresh), truncated_after: some(cut), added: fresh))
    else
      some(Merge(log: append(log, fresh), truncated_after: none, added: fresh))
    end
  end
end
