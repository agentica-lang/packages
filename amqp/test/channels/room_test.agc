import Rooms from "../../src/channels/room"

# The room of the writer for publishes, through its public functions: what waits is what was queued and not yet
# written, and a publish fits when both budgets hold, except that one that finds nothing waiting always goes.
private

def test_an_empty_room_takes_a_publish_of_any_size() -> Result[Void]
  room = Rooms.new(100, 2)
  try Test.eq(Rooms.fits?(room, 100), true)
  Test.eq(Rooms.fits?(room, 5_000), true)
end

def test_what_waits_in_bytes_is_within_the_budget_with_the_new_publish() -> Result[Void]
  room = Rooms.queue(Rooms.new(100, 10), 60)
  try Test.eq(Rooms.fits?(room, 40), true)
  try Test.eq(Rooms.fits?(room, 41), false)

  # The writer wrote 60 bytes of it: nothing waits, and a publish over the budget goes.
  Test.eq(Rooms.fits?(Rooms.written(room, 60, 1), 500), true)
end

def test_what_waits_in_items_is_within_the_budget_whatever_the_size() -> Result[Void]
  room = Rooms.queue(Rooms.queue(Rooms.new(1_000, 2), 1), 1)
  try Test.eq(Rooms.fits?(room, 1), false)
  try Test.eq(Rooms.fits?(Rooms.written(room, 1, 1), 1), true)
  Test.eq(Rooms.fits?(Rooms.written(room, 2, 2), 1), true)
end

# Each count of the writer is the total since the connection opened, so a later report replaces an earlier one.
def test_the_writer_tells_its_totals_and_the_last_one_counts() -> Result[Void]
  room = Rooms.new(100, 3)
  for size in [30, 30, 30]
    room = Rooms.queue(room, size)
  end

  try Test.eq(Rooms.fits?(room, 1), false)
  try Test.eq(Rooms.fits?(Rooms.written(room, 30, 1), 1), true)
  try Test.eq(Rooms.fits?(Rooms.written(Rooms.written(room, 30, 1), 90, 3), 500), true)
  Test.eq(Rooms.fits?(Rooms.written(room, 30, 1), 41), false)
end
