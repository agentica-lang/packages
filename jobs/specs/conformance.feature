Feature: The conformance suite
  The suite is the contract that every backend must pass. It makes a fresh backend for each case and moves a manual
  clock, so no case sleeps. A backend package runs the same suite with its own maker.

  Scenario: The memory backend passes every contract case
    When the suite runs on the memory backend
    Then the suite has 39 cases
    And no case failed
    And the case "ack removes the job, and a second ack fails" passed
    And the case "eight tasks fetch 200 jobs at once and each job is delivered once" passed

  Scenario: The suite fails a backend whose ack never fails
    When the suite runs on a memory backend whose ack never fails
    Then the case "ack removes the job, and a second ack fails" failed
    And the case "a leased job is not fetched again, and comes back when its lease expires" failed
    And the case "a fetch of an empty queue gives no jobs" passed

  Scenario: The suite fails a backend that ignores the wait of a fetch
    When the suite runs on a memory backend that ignores the wait of a fetch
    Then the case "a fetch that waits gets a job that is enqueued meanwhile" failed
    And the case "a fetch that waits gives no jobs when its time is up" failed
    And the case "a fetch that waits for a scheduled job gets it when it is due" failed
    And the case "a fetch of an empty queue gives no jobs" passed

  Scenario: The suite fails a backend that ignores max_per_group
    When the suite runs on a memory backend that ignores max_per_group
    Then the case "a full group is skipped while the jobs of other groups are served" failed
    And the case "an ack frees the place of a group" failed
    And the case "max_per_group 0 is no limit, and a job with no group is never limited" passed

  Scenario: The suite fails a backend whose nack and extend work after close
    When the suite runs on a memory backend whose nack and extend work after close
    Then the case "after close, calls fail with jobs.closed, and a second close does nothing" failed
    And the case "ack removes the job, and a second ack fails" passed

  # The cases of the manual clock prove the rules of time. These run each real-clock path of the suite once (a backend
  # with no injected clock takes them): a wait that ends, a lease that ends, a job that becomes due, a fetch that waits
  # for it, the long wait of a dead job, the timing of extend, and a full group that a lease expiry frees.
  Scenario Outline: A backend that does not follow an injected clock runs the cases on time on the real clock
    Then the case "<case>" passes on a memory backend that reads the real clock

    Examples:
      | case                                                                     |
      | a fetch that waits gives no jobs when its time is up                     |
      | a leased job is not fetched again, and comes back when its lease expires |
      | a job is not delivered before its time                                   |
      | a fetch that waits for a scheduled job gets it when it is due            |
      | a dead job is never delivered again, and is counted                      |
      | extend moves the end of the lease, and the job comes back at the new end |
      | a fetch that waits for a full group gets a job when a lease expires      |
