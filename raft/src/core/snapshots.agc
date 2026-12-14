## A snapshot in chunks (Figure 13 of the Raft paper): the chunk that a leader sends from an offset, and what a follower
## makes of the chunks that come, in any order and more than once. Pure.

import Types from "../types"
import Rpc from "rpc"

## What a follower holds of the snapshot that a leader is sending it: the chunks from the first up to `received` bytes,
## of the snapshot that ends at `last_index` and that this leader sends in this term.
struct Incoming
  leader: String
  term: Int
  last_index: Int
  last_term: Int
  members: List[Types.Member]
  machine_version: Int
  parts: List[Bytes]
  received: Int
end

## What one chunk did: what the follower holds now, how many bytes of the snapshot from the start (the reply to the
## leader), and the whole snapshot when this chunk was the last.
struct Taken
  incoming: Optional[Incoming]
  received: Int
  snapshot: Optional[Types.Snapshot]
end

## A part of the bytes of a snapshot.
struct Chunk
  offset: Int
  data: Bytes
  done: Bool
end

## The chunk of `snapshot` from `offset`, at most `max_bytes` long (at least one byte). The bytes of the message
## besides the data are the shell's to leave room for (`Rpc.install_overhead`).
def chunk(snapshot: Types.Snapshot, offset: Int, max_bytes: Int) -> Chunk
  size = snapshot.bytes.size
  start = offset.clamp(0, size)
  data = snapshot.bytes.slice(start, (size - start).clamp(0, max(max_bytes, 1)))
  Chunk(offset: start, data: data, done: start + data.size >= size)
end

## Takes a chunk. The first chunk of a snapshot starts it, whatever the follower held before; the one that follows the
## bytes held is added; a chunk that is repeated, or comes ahead of the ones before it, changes nothing and the answer
## says how far the follower is, so the leader goes on from there.
def take(held: Optional[Incoming], term: Int, install: Rpc.InstallSnapshot) -> Taken
  case current(held, term, install)
    some(incoming) ->
      if install.offset == incoming.received
        add(incoming, install)
      else
        Taken(incoming: held, received: incoming.received, snapshot: none)
      end

    none ->
      if install.offset == 0
        add(begin(term, install), install)
      else
        Taken(incoming: held, received: 0, snapshot: none)
      end
  end
end

private

def max(a: Int, b: Int) -> Int
  if a > b
    a
  else
    b
  end
end

# What is held, when it is of the snapshot that this chunk belongs to.
def current(held: Optional[Incoming], term: Int, install: Rpc.InstallSnapshot) -> Optional[Incoming]
  case held
    some(incoming) if (
      incoming.leader == install.leader and
      incoming.term == term and
      incoming.last_index == install.last_index and
      incoming.last_term == install.last_term
    ) ->
      held

    _ -> none
  end
end

def begin(term: Int, install: Rpc.InstallSnapshot) -> Incoming
  Incoming(
    leader: install.leader,
    term: term,
    last_index: install.last_index,
    last_term: install.last_term,
    members: install.members,
    machine_version: install.machine_version,
    parts: [],
    received: 0,
  )
end

def add(incoming: Incoming, install: Rpc.InstallSnapshot) -> Taken
  grown = incoming.with(parts: incoming.parts.push(install.data), received: incoming.received + install.data.size)
  if install.done
    whole = Types.Snapshot(
      index: grown.last_index,
      term: grown.last_term,
      members: grown.members,
      bytes: Bytes.concat(grown.parts),
      machine_version: grown.machine_version,
    )

    Taken(incoming: none, received: grown.received, snapshot: some(whole))
  else
    Taken(incoming: some(grown), received: grown.received, snapshot: none)
  end
end
