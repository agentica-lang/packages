## The room of the writer for publishes, as values. The writer holds at most `bytes` of commands that it has not written
## and `items` of them (a command of any size goes when nothing waits, so a command over the budget is not stuck for
## ever). The session counts what it queues, the writer tells what it has written, and what is in between waits. The
## session's own frames (a heartbeat, a close) are counted, but never held back: only a publish asks for room.

## The budget, and the totals of the connection since it opened: what was queued and what the writer has written.
struct Room
  private

  bytes: Int
  items: Int
  queued_bytes: Int
  queued_items: Int
  written_bytes: Int
  written_items: Int
end

## An empty room with a budget of `bytes` and `items`.
def new(bytes: Int, items: Int) -> Room
  Room(bytes: bytes, items: items, queued_bytes: 0, queued_items: 0, written_bytes: 0, written_items: 0)
end

## A frame, or a block of frames that is one item of the writer, of `size` bytes was queued.
def queue(room: Room, size: Int) -> Room
  room.with(queued_bytes: room.queued_bytes + size, queued_items: room.queued_items + 1)
end

## What the writer has written in all, as it tells it.
def written(room: Room, bytes: Int, items: Int) -> Room = room.with(written_bytes: bytes, written_items: items)

## Whether a publish of `size` bytes may be queued: fewer items wait than the budget, and either nothing waits or what
## waits and the publish are within the bytes.
def fits?(room: Room, size: Int) -> Bool
  return false if room.queued_items - room.written_items >= room.items

  waiting = room.queued_bytes - room.written_bytes
  waiting == 0 or waiting + size <= room.bytes
end
