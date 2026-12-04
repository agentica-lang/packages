Feature: A node that leaves
  A node that leaves tells its peers, which drop it as left and not as down, and do not dial it for their left_ms. A
  node that only stops is down, and the peers of its list dial it until it answers.

  Scenario: A peer that leaves is told as left, not as down
    Given the node "alpha" starts with the cookie "the-cookie-of-the-cluster" and a heartbeat of 100 ms
    And "alpha" watches the peers coming and going
    And the node "beta" starts with the cookie "the-cookie-of-the-cluster" and dials "alpha"
    And "alpha" has the peers "beta" within 5000 ms
    When the node "beta" leaves
    Then the events of "alpha" within 3000 ms:
      | node_up beta   |
      | node_left beta |
    And "alpha" has the peers "" within 3000 ms

  Scenario: A node that leaves hears no event of its own
    Given the node "beta" starts with the cookie "the-cookie-of-the-cluster"
    And "beta" watches the peers coming and going
    And the node "alpha" starts with the cookie "the-cookie-of-the-cluster" and dials "beta"
    And "beta" has the peers "alpha" within 5000 ms
    When the node "beta" leaves
    Then "alpha" has the peers "" within 3000 ms
    And the events of "beta" within 500 ms:
      | node_up alpha |

  Scenario: A peer of the list that left is left alone with the default interval
    Given the node "beta" starts with the cookie "the-cookie-of-the-cluster"
    And the node "alpha" starts with the cookie "the-cookie-of-the-cluster", dials "beta" and retries every 100 ms
    And "alpha" has the peers "beta" within 5000 ms
    When the node "beta" leaves
    And "alpha" has the peers "" within 3000 ms
    And the node "beta" starts again on the port of its first run with the cookie "the-cookie-of-the-cluster"
    Then "alpha" dials 0 times in 1500 ms
    And "alpha" has the peers "" within 1 ms

  Scenario: A peer of the list that left can reconnect when its time ends
    Given the node "beta" starts with the cookie "the-cookie-of-the-cluster"
    And the node "alpha" starts with the cookie "the-cookie-of-the-cluster", dials "beta", retries every 100 ms and leaves a node that left alone for 600 ms
    And "alpha" has the peers "beta" within 5000 ms
    When the node "beta" leaves
    And "alpha" has the peers "" within 3000 ms
    And the node "beta" starts again on the port of its first run with the cookie "the-cookie-of-the-cluster"
    Then "alpha" has the peers "beta" within 1000 ms

  Scenario: A node with no peers leaves
    Given the node "alpha" starts with the cookie "the-cookie-of-the-cluster"
    Then the node "alpha" leaves
