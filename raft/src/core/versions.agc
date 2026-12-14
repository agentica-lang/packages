## The version of the state machine of a group (machine versions, as in ra): the leader writes it in the log as a
## `Version` entry, so every member applies each command under the same version, and a rolling upgrade never makes
## members that run different programs disagree. Pure.
##
## A leader raises the version to the newest that every member supports, and only once it has heard from every one of
## them in its term: a majority is not enough, as a member that is not in it would meet an entry that it cannot apply.
## The version of the group never goes down.

import Types from "../types"
import Log from "log"
import {Node, Role, peers, progress_of} from "node"

## What a `Version` entry holds.
struct Change
  version: Int
end

## The data of a `Version` entry.
def data(version: Int) -> Bytes
  # A struct of one Int always encodes.
  Term.encode(Change(version: version)).unwrap!
end

## The version that a `Version` entry holds. A `raft.corrupt` error when it is not a change that decodes.
def read(entry: Types.Entry) -> Result[Int]
  case Term.decode(entry.data, Change)
    ok(change) if change.version >= 0 -> ok(change.version)
    _ -> error("raft: the version entry at #{entry.index} does not hold a version", kind: Types.CORRUPT)
  end
end

## The version that a snapshot has: that of the state machine at its index, 0 with no snapshot.
def of_snapshot(snapshot: Optional[Types.Snapshot]) -> Int
  snapshot.map(->(taken) { taken.machine_version }).unwrap_or(Types.MACHINE_VERSION)
end

## The version that the log and the snapshot give the group: the highest of their `Version` entries. An entry that does
## not decode counts for nothing here: `Core.recover` refuses a saved log that holds one, and one that a leader sent
## fails `apply` of every member that gets to it, so no member goes on past it under a version of its own.
def logged(log: Log.Log, snapshot: Optional[Types.Snapshot]) -> Int
  held = of_snapshot(snapshot)
  entries = Log.to_list(log).select(->(entry) { entry.kind == Types.EntryKind.Version })
  ([held] + entries.map(->(entry) { read(entry).unwrap_or(held) })).max.unwrap_or(held)
end

## Whether the log holds a `Version` entry that does not decode.
def corrupt?(log: Log.Log) -> Bool
  Log.to_list(log).any?(->(entry) { entry.kind == Types.EntryKind.Version and not read(entry).ok? })
end

## Whether a machine that supports versions up to `supported` can apply under `version`: a `raft.unsupported_version`
## error when it cannot, and `raft.corrupt` for a version below 0.
def supports(supported: Int, version: Int) -> Result[Void]
  if version < 0
    error("raft: the version #{version} is not one", kind: Types.CORRUPT)
  elsif version <= supported
    ok()
  else
    error(
      "raft: the machine supports version #{supported} and the group is at #{version}",
      kind: Types.UNSUPPORTED_VERSION,
    )
  end
end

## What the leader knows of the version of a peer after a reply that says `reported`: a peer that says a version below 0
## has said nothing, and the leader waits for one that does.
def noted(known: Optional[Int], reported: Int) -> Optional[Int]
  if reported < 0
    known
  else
    some(reported)
  end
end

## The version that a leader may raise the group to now: the newest that it and every peer support, when it is above
## the version of its log.
def raised(node: Node) -> Optional[Int]
  versions = peers(node).map(->(peer) { progress_of(node, peer).version })
  return none if node.role != Role.Leader or versions.any?(->(version) { version.none? })

  everyone = [node.config.version] + versions.map(->(version) { version.unwrap_or(node.config.version) })
  top = everyone.min.unwrap_or(node.logged_version)
  if top > node.logged_version
    some(top)
  else
    none
  end
end
