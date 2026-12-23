Feature: The page for Prometheus
  A program makes its metrics, writes to them and prints the page in the text format 0.0.4.

  Scenario: Counters, gauges and histograms, in the order they were made and the series by their labels
    Given the program argument "kinds"
    And the Agentica program "page.agc"
    When the program exits with code 0 within 5000 milliseconds
    Then stdout is:
      """
      # HELP packets_total Packets read.
      # TYPE packets_total counter
      packets_total{kind="chat",way="in"} 1
      packets_total{kind="walk",way="in"} 3
      # HELP bytes_total Bytes read.
      # TYPE bytes_total counter
      bytes_total 36028797018963964
      # HELP players Players online.
      # TYPE players gauge
      players 38
      # HELP load_ratio Load, 0 to 1.
      # TYPE load_ratio gauge
      load_ratio 0.25
      # HELP tick_seconds Time of a tick.
      # TYPE tick_seconds histogram
      tick_seconds_bucket{map="1",le="0.005"} 3
      tick_seconds_bucket{map="1",le="0.1"} 5
      tick_seconds_bucket{map="1",le="2"} 6
      tick_seconds_bucket{map="1",le="+Inf"} 8
      tick_seconds_sum{map="1"} 64.116
      tick_seconds_count{map="1"} 8

      """

  Scenario: What would break a line is escaped
    Given the program argument "escapes"
    And the Agentica program "page.agc"
    When the program exits with code 0 within 5000 milliseconds
    Then stdout is:
      """
      # HELP odd A \\ and\na line.
      # TYPE odd gauge
      odd{value="say \"hi\"\\\nbye ñ }"} 1

      """

  Scenario: Label values past the limit share one series, and are counted
    Given the program argument "limit"
    And the Agentica program "page.agc"
    When the program exits with code 0 within 5000 milliseconds
    Then stdout is:
      """
      # HELP hits_total Hits.
      # TYPE hits_total counter
      hits_total{path="/a"} 2
      hits_total{path="/b"} 2
      hits_total{path="other"} 4
      # HELP metrics_problems_total Series and writes that a metric refused.
      # TYPE metrics_problems_total counter
      metrics_problems_total{metric="hits_total",problem="labels"} 2
      metrics_problems_total{metric="hits_total",problem="series_limit"} 2

      """

  Scenario: A write that makes no sense changes nothing, and is counted
    Given the program argument "writes"
    And the Agentica program "page.agc"
    When the program exits with code 0 within 5000 milliseconds
    Then stdout is:
      """
      # HELP hits_total Hits.
      # TYPE hits_total counter
      hits_total 9
      # HELP load_ratio Load.
      # TYPE load_ratio gauge
      load_ratio 0.5
      # HELP metrics_problems_total Series and writes that a metric refused.
      # TYPE metrics_problems_total counter
      metrics_problems_total{metric="hits_total",problem="value"} 1
      metrics_problems_total{metric="load_ratio",problem="value"} 3

      """

  Scenario: A total that is full refuses the next write, and does not stop the program
    Given the program argument "full"
    And the Agentica program "page.agc"
    When the program exits with code 0 within 5000 milliseconds
    Then stdout is:
      """
      # HELP hits_total Hits.
      # TYPE hits_total counter
      hits_total 4611686018427387904
      # HELP level Level.
      # TYPE level gauge
      level 4611686018427387904
      # HELP depth Depth.
      # TYPE depth gauge
      depth -4611686018427387904
      # HELP time_seconds Times.
      # TYPE time_seconds histogram
      time_seconds_bucket{le="1"} 0
      time_seconds_bucket{le="+Inf"} 512
      time_seconds_sum 4611686018427387904
      time_seconds_count 512
      # HELP metrics_problems_total Series and writes that a metric refused.
      # TYPE metrics_problems_total counter
      metrics_problems_total{metric="depth",problem="value"} 588
      metrics_problems_total{metric="hits_total",problem="value"} 588
      metrics_problems_total{metric="level",problem="value"} 588
      metrics_problems_total{metric="time_seconds",problem="value"} 588

      """

  Scenario: A total that would pass the most stays at the most, on every page
    Given the program argument "largest"
    And the Agentica program "page.agc"
    When the program exits with code 0 within 5000 milliseconds
    Then stdout is:
      """
      # HELP hits_total Hits.
      # TYPE hits_total counter
      hits_total 4611686018427387904
      # HELP level Level.
      # TYPE level gauge
      level -4611686018427387904
      # HELP busy_seconds_total Busy.
      # TYPE busy_seconds_total counter
      busy_seconds_total 9007199.254740993
      # HELP metrics_problems_total Series and writes that a metric refused.
      # TYPE metrics_problems_total counter
      metrics_problems_total{metric="hits_total",problem="value"} 1
      metrics_problems_total{metric="level",problem="value"} 1
      # HELP hits_total Hits.
      # TYPE hits_total counter
      hits_total 4611686018427387904
      # HELP level Level.
      # TYPE level gauge
      level -4611686018427387904
      # HELP busy_seconds_total Busy.
      # TYPE busy_seconds_total counter
      busy_seconds_total 9007199.254740993
      # HELP metrics_problems_total Series and writes that a metric refused.
      # TYPE metrics_problems_total counter
      metrics_problems_total{metric="hits_total",problem="value"} 2
      metrics_problems_total{metric="level",problem="value"} 2
      # HELP hits_total Hits.
      # TYPE hits_total counter
      hits_total 4611686018427387904
      # HELP level Level.
      # TYPE level gauge
      level -4611686018427387904
      # HELP busy_seconds_total Busy.
      # TYPE busy_seconds_total counter
      busy_seconds_total 9007199.254740993
      # HELP metrics_problems_total Series and writes that a metric refused.
      # TYPE metrics_problems_total counter
      metrics_problems_total{metric="hits_total",problem="value"} 3
      metrics_problems_total{metric="level",problem="value"} 3

      """

  Scenario: A name that Prometheus would not read, or that is taken, is refused
    Given the program argument "refused"
    And the Agentica program "page.agc"
    When the program exits with code 0 within 5000 milliseconds
    Then stdout is:
      """
      metrics.name
      metrics.name
      metrics.name
      metrics.duplicate
      metrics.duplicate
      metrics.name
      metrics.name
      metrics.label
      metrics.label
      metrics.label
      argument
      argument
      argument
      argument
      made

      """
