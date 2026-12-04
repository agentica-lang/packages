import Jobs from "../src/jobs"
import Store from "../src/store"

private

NOW = 1_000_000
LEASE_MS = 1_000

def new_job(max_attempts: Int) -> Jobs.NewJob = Jobs.NewJob(queue: "q", payload: "a".bytes, max_attempts: max_attempts)

def retry(at_ms: Int, message: Optional[String]) -> Jobs.Nack
  Jobs.Nack.Retry(Jobs.Later(at_ms: at_ms, error: message))
end

def with_job(new: Jobs.NewJob) -> Result[Store.Store]
  added = try Store.enqueue(Store.empty(10, 10), NOW, [new])
  ok(added.store)
end

# One more job in the store, and whether it was a duplicate.
def add(store: Store.Store, new: Jobs.NewJob) -> Result[Store.Added] = Store.enqueue(store, NOW, [new])

def take(store: Store.Store, now: Int) -> Result[Store.Taken]
  Store.take(store, now, Jobs.Fetch(queue: "q", lease_ms: LEASE_MS))
end

# The store with one job that is leased once.
def leased(new: Jobs.NewJob) -> Result[Store.Taken] = take(try with_job(new), NOW)

def counts(store: Store.Store, now: Int) -> Jobs.Counts = Store.counts(store, now, "q")

def counted(ready: Int, scheduled: Int, leased: Int, dead: Int) -> Jobs.Counts
  Jobs.Counts(ready: ready, scheduled: scheduled, leased: leased, dead: dead)
end

def in_group(group: String, text: String) -> Jobs.NewJob
  Jobs.NewJob(queue: "q", payload: text.bytes, group: some(group))
end

# The store with the jobs of group "g" added, a fetch of up to `max` with a limit, and what it gave.
def fetch_limited(store: Store.Store, now: Int, max: Int, limit: Int) -> Result[Store.Taken]
  Store.take(store, now, Jobs.Fetch(queue: "q", max: max, lease_ms: LEASE_MS, max_per_group: limit))
end

# A group of `size` jobs with one leased under a limit of 1, and the fetch that then finds the group full.
def held_group(size: Int) -> Result[Store.Taken]
  jobs = (1..size).map(->(n) { in_group("g", "j#{n}") })
  added = try Store.enqueue(Store.empty(5000, 10), NOW, jobs)
  first = try fetch_limited(added.store, NOW, 1, 1)
  fetch_limited(first.store, NOW, 1, 1)
end

def texts(taken: Store.Taken) -> List[String]
  taken.leases.map(->(held) { String.from_bytes(held.job.payload).unwrap_or("?") })
end

def main() -> Void
  Test.run([
    Test.test("extend counts the new end from the time of the call, not of the fetch") do
      taken = try leased(new_job(5))
      extended = try Store.extend(taken.store, NOW + 500, taken.leases[0], 5_000)
      try Test.eq(extended.lease.expires_at_ms, NOW + 5_500)
      try Test.eq(counts(Store.tick(extended.store, NOW + 5_499), NOW + 5_499), counted(0, 0, 1, 0))
      return Test.eq(counts(Store.tick(extended.store, NOW + 5_500), NOW + 5_500), counted(1, 0, 0, 0))
    end,
    Test.test(
      "a fetch passes over a full group in as many steps for 10 jobs as for 1000, and over each full group once",
    ) do
      small = try held_group(10)
      big = try held_group(1000)
      try Test.eq(small.leases, [])
      try Test.eq(small.held_back, true)
      try Test.eq(big.visits, small.visits)
      try Test.eq(big.visits <= 3, true)
      many: List[Jobs.NewJob] = []
      for group in ["a", "b", "c", "d"]
        many = many + (1..50).map(->(n) { in_group(group, "#{group}#{n}") })
      end

      added = try Store.enqueue(Store.empty(5000, 10), NOW, many)
      first = try fetch_limited(added.store, NOW, 4, 1)
      again = try fetch_limited(first.store, NOW, 4, 1)
      try Test.eq(again.leases, [])
      return Test.eq(again.visits <= 5, true)
    end,
    Test.test("a job that comes back ahead of its group again and again does not make a held fetch visit more") do
      added = try Store.enqueue(
        Store.empty(100, 10),
        NOW,
        [in_group("g", "s1"), in_group("g", "s2"), in_group("g", "s3")],
      )

      store = added.store
      for _ in 1..300
        taken = try fetch_limited(store, NOW, 1, 0)
        store = try Store.nack(taken.store, taken.leases[0], Jobs.Nack.Release)
      end

      first = try fetch_limited(store, NOW, 1, 1)
      try Test.eq(texts(first), ["s1"])
      held = try fetch_limited(first.store, NOW, 1, 1)
      try Test.eq(held.leases, [])
      try Test.eq(held.visits <= 12, true)
      freed = try Store.ack(held.store, first.leases[0])
      return Test.eq(texts(try fetch_limited(freed, NOW, 1, 1)), ["s2"])
    end,
    Test.test("jobs of a group that come each ahead of the one before do not make a held fetch visit more") do
      jobs = (1..300).map(
        ->(n) { Jobs.NewJob(queue: "q", payload: "j#{n}".bytes, group: some("g"), run_at_ms: NOW - n) },
      )

      added = try Store.enqueue(Store.empty(1000, 10), NOW, jobs)
      first = try fetch_limited(added.store, NOW, 1, 1)
      try Test.eq(texts(first), ["j300"])
      held = try fetch_limited(first.store, NOW, 1, 1)
      try Test.eq(held.leases, [])
      return Test.eq(held.visits <= 12, true)
    end,
    Test.test(
      "the next job time is a job that is not due: a held job has none, and the end of a lease is its own time",
    ) do
      added = try Store.enqueue(
        Store.empty(10, 10),
        NOW,
        [in_group("g", "x"), in_group("g", "y"), Jobs.NewJob(queue: "q", payload: "z".bytes, run_at_ms: NOW + 500)],
      )

      first = try fetch_limited(added.store, NOW, 1, 1)
      try Test.eq(Store.next_job_at(first.store, "q", NOW), some(NOW + 500))
      try Test.eq(Store.next_expiry(first.store), some(NOW + LEASE_MS))
      only_held = try Store.enqueue(Store.empty(10, 10), NOW, [in_group("g", "x"), in_group("g", "y")])
      held = try fetch_limited(only_held.store, NOW, 1, 1)
      try Test.eq(Store.next_job_at(held.store, "q", NOW), none)
      return Test.eq(Store.next_expiry(held.store), some(NOW + LEASE_MS))
    end,
    Test.test(
      "the count of changes moves when a job waits or a lease ends, and not when a fetch takes or finds nothing",
    ) do
      added = try Store.enqueue(Store.empty(10, 10), NOW, [in_group("g", "x"), in_group("g", "y")])
      first = try fetch_limited(added.store, NOW, 1, 1)
      held = try fetch_limited(first.store, NOW, 1, 1)
      try Test.eq(first.store.changes, added.store.changes)
      try Test.eq(held.store.changes, added.store.changes)
      try Test.eq((try Store.ack(first.store, first.leases[0])).changes, added.store.changes + 1)
      return Test.eq((try add(first.store, in_group("g", "z"))).store.changes, added.store.changes + 1)
    end,
    Test.test("every end of a lease frees its group: ack, retry, release, dead, expiry and a fetch nobody got") do
      added = try Store.enqueue(Store.empty(10, 10), NOW, [in_group("g", "x"), in_group("g", "y")])
      first = try fetch_limited(added.store, NOW, 1, 1)
      held = first.leases[0]
      ends = [
        try Store.ack(first.store, held),
        try Store.nack(first.store, held, retry(NOW, none)),
        try Store.nack(first.store, held, Jobs.Nack.Release),
        try Store.nack(first.store, held, Jobs.Nack.Dead("no")),
        Store.tick(first.store, NOW + LEASE_MS),
        Store.untake(first.store, first.leases),
      ]

      for after in ends
        try Test.eq(texts(try fetch_limited(after, NOW + LEASE_MS, 1, 1)).size, 1)
      end

      return Test.eq(texts(try fetch_limited(first.store, NOW, 1, 1)), [])
    end,
    Test.test("jobs that nobody received go back without counting the delivery") do
      taken = try leased(new_job(5))
      try Test.eq(taken.leases[0].job.attempt, 1)
      back = Store.untake(taken.store, taken.leases)
      again = try take(back, NOW)
      try Test.eq(again.leases[0].job.attempt, 1)
      return Test.eq(counts(again.store, NOW), counted(0, 0, 1, 0))
    end,
    Test.test("a dead job keeps the error, whether it was killed, ran out of attempts or its last lease expired") do
      taken = try leased(new_job(5))
      killed = try Store.nack(taken.store, taken.leases[0], Jobs.Nack.Dead("bad input"))
      try Test.eq(killed.dead[0].job.last_error, some("bad input"))
      last = try leased(new_job(1))
      retried = try Store.nack(last.store, last.leases[0], retry(NOW, none))
      try Test.eq(retried.dead[0].job.last_error, some("no attempts left"))
      said = try Store.nack(last.store, last.leases[0], retry(NOW, some("boom")))
      try Test.eq(said.dead[0].job.last_error, some("boom"))
      over = Store.tick(last.store, NOW + LEASE_MS)
      return Test.eq(over.dead[0].job.last_error, some("the lease expired on the last attempt"))
    end,
  ])
end
