Feature: Many writers
  Tasks write to the same metrics at the same time, while pages are read.

  Scenario: Nothing is lost, and each page read meanwhile agrees with itself and with the one before
    Given the program argument "totals"
    And the Agentica program "writers.agc"
    When the program exits with code 0 within 20000 milliseconds
    Then stdout is:
      """
      pages in between: true
      # HELP hits_total Hits.
      # TYPE hits_total counter
      hits_total{kind="a"} 13336
      hits_total{kind="b"} 13336
      hits_total{kind="c"} 13328
      # HELP time_seconds Times.
      # TYPE time_seconds histogram
      time_seconds_bucket{le="0.1"} 16001
      time_seconds_bucket{le="0.2"} 24001
      time_seconds_bucket{le="0.3"} 32001
      time_seconds_bucket{le="+Inf"} 40001
      time_seconds_sum 8000
      time_seconds_count 40001
      # HELP busy_seconds_total Busy.
      # TYPE busy_seconds_total counter
      busy_seconds_total 4000

      """

  Scenario: Tasks that race for the last series make exactly the limit and the shared one
    Given the program argument "limit"
    And the Agentica program "writers.agc"
    When the program exits with code 0 within 20000 milliseconds
    Then stdout is:
      """
      series: 51
      hits: 800

      """

  Scenario: Tasks that race to make the same series take one place, so none is sent to the shared one
    Given the program argument "same"
    And the Agentica program "writers.agc"
    When the program exits with code 0 within 20000 milliseconds
    Then stdout is:
      """
      rounds with a wrong series: 0

      """

  Scenario: A counter that pages read at once raise to a total never goes back
    Given the program argument "raise"
    And the Agentica program "writers.agc"
    When the program exits with code 0 within 20000 milliseconds
    Then stdout is:
      """
      pages that went back: 0
      # HELP seen_total Seen.
      # TYPE seen_total counter
      seen_total 24000

      """
