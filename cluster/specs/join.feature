Feature: A node that joins a running cluster
  A node joins through any member, the seed: the seed hands it the members that it is linked with, each at the address
  that the member advertises, and the node dials them all. A member advertises where it listens, unless its options
  say another address.

  Scenario: A node that joins through a seed links to every member
    Given the node "alpha" starts with the cookie "the-cookie-of-the-cluster"
    And the node "beta" starts with the cookie "the-cookie-of-the-cluster" and dials "alpha"
    And "alpha" has the peers "beta" within 5000 ms
    And the node "gamma" starts with the cookie "the-cookie-of-the-cluster"
    When "gamma" joins the cluster through "alpha"
    Then "gamma" has the peers "alpha, beta" within 1 ms
    And "beta" has the peers "alpha, gamma" within 5000 ms
    And "alpha" has the peers "beta, gamma" within 5000 ms

  Scenario: A member is dialed at the address that it advertises
    Given the node "alpha" starts with the cookie "the-cookie-of-the-cluster"
    And the node "beta" starts with the cookie "the-cookie-of-the-cluster", dials "alpha" and advertises "127.0.0.1:1"
    And "alpha" has the peers "beta" within 5000 ms
    And the node "gamma" starts with the cookie "the-cookie-of-the-cluster"
    When "gamma" joins the cluster through "alpha"
    Then "gamma" has the peers "alpha" within 1 ms
    And "gamma" still has the peers "alpha" 500 ms later

  Scenario: A node that joined dials the members again when their links end
    Given the node "alpha" starts with the cookie "the-cookie-of-the-cluster"
    And the node "beta" starts with the cookie "the-cookie-of-the-cluster" and dials "alpha"
    And "alpha" has the peers "beta" within 5000 ms
    And the node "gamma" starts with the cookie "the-cookie-of-the-cluster", retries every 100 ms and leaves a node that left alone for 200 ms
    And "gamma" joins the cluster through "alpha"
    And "gamma" has the peers "alpha, beta" within 1 ms
    When the node "beta" stops
    And "gamma" has the peers "alpha" within 3000 ms
    And the node "beta" starts again on the port of its first run with the cookie "the-cookie-of-the-cluster"
    And the node "alpha" stops
    And the node "alpha" starts again on the port of its first run with the cookie "the-cookie-of-the-cluster"
    Then "gamma" has the peers "alpha, beta" within 5000 ms

  # Nothing else dials beta here (alpha has no list), so a link to beta again could only come from gamma.
  Scenario: A member that left is not dialed again by the node that joined
    Given the node "alpha" starts with the cookie "the-cookie-of-the-cluster"
    And the node "beta" starts with the cookie "the-cookie-of-the-cluster" and dials "alpha"
    And "alpha" has the peers "beta" within 5000 ms
    And the node "gamma" starts with the cookie "the-cookie-of-the-cluster", retries every 100 ms and leaves a node that left alone for 200 ms
    And "gamma" joins the cluster through "alpha"
    And "gamma" has the peers "alpha, beta" within 1 ms
    When the node "beta" leaves
    And "gamma" has the peers "alpha" within 3000 ms
    And the node "beta" starts again on the port of its first run with the cookie "the-cookie-of-the-cluster"
    Then "gamma" still has the peers "alpha" 1000 ms later

  Scenario: Joining through an address where no node listens fails
    Given the node "gamma" starts with the cookie "the-cookie-of-the-cluster"
    Then "gamma" joins the cluster through the address "127.0.0.1:1" and it fails with "cluster.unreachable"

  Scenario Outline: An advertised address that is not valid is refused at start
    Then starting the node "alpha" that advertises "<address>" fails with "cluster.argument"

    Examples:
      | address               |
      | nowhere               |
      | beta@127.0.0.1:7000   |
      | 127.0.0.1:0           |
      | 192.0.2.10:7000       |
