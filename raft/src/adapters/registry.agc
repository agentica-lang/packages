## A table of names that tasks share, for values that an `ATS` cannot hold (functions): a channel of one item is the
## lock, and a task that wants the table takes it and puts it back. A task that is cancelled while it holds the table
## leaves it taken, so only the adapters of tests use it, from tasks that nobody cancels in the middle: the transport on
## `cluster` keeps its tables in tasks of its own.

struct Registry[V]
  cell: Channel[Map[String, V]]
end

def new[V]() -> Registry[V]
  cell: Channel[Map[String, V]] = Channel.new(1)
  _ = cell.send({}, 0)
  Registry(cell: cell)
end

## Puts the value under the name, whatever was there.
def put[V](registry: Registry[V], name: String, value: V) -> Void
  give(registry, take(registry).put(name, value))
end

## False when the name is taken.
def put_new[V](registry: Registry[V], name: String, value: V) -> Bool
  table = take(registry)
  if table.has_key?(name)
    give(registry, table)
    false
  else
    give(registry, table.put(name, value))
    true
  end
end

def delete[V](registry: Registry[V], name: String) -> Void
  give(registry, take(registry).delete(name))
end

## Takes the name out only when `same` says that the value it holds is the one to take out.
def delete_when[V](registry: Registry[V], name: String, same: Fn[V, Bool]) -> Void
  table = take(registry)
  case table.get(name)
    some(held) if same.call(held) -> give(registry, table.delete(name))
    _ -> give(registry, table)
  end
end

def get[V](registry: Registry[V], name: String) -> Optional[V]
  table = take(registry)
  give(registry, table)
  table.get(name)
end

## The values that the table holds now, in the order they were put.
def values[V](registry: Registry[V]) -> List[V]
  table = take(registry)
  give(registry, table)
  table.values
end

def names[V](registry: Registry[V]) -> List[String]
  table = take(registry)
  give(registry, table)
  table.keys.sort
end

private

# The table is held for a few steps, so a wait of this length means that a task died with it.
LOCK_MS = 5_000

def take[V](registry: Registry[V]) -> Map[String, V] = registry.cell.recv(LOCK_MS).unwrap!

def give[V](registry: Registry[V], table: Map[String, V]) -> Void
  _ = registry.cell.send(table, LOCK_MS)
end
