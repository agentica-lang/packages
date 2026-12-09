Feature: Groups of mailboxes
  A mailbox of a node can join a group, and every node that is connected to it sees the members of the group, its own
  and the ones of its peers. A node that connects later is told too, and the memberships of a peer end with its link.

  Scenario: The nodes see each other's members
    Given the node "alpha" starts with the cookie "the-cookie-of-the-cluster"
    And the node "beta" starts with the cookie "the-cookie-of-the-cluster" and dials "alpha"
    And "alpha" has the peers "beta" within 5000 ms
    And "alpha" has the mailbox "jobs"
    And "beta" has the mailbox "jobs"
    And "beta" has the mailbox "audit"
    When "alpha" joins the group "workers" with the mailbox "jobs"
    And "beta" joins the group "workers" with the mailbox "jobs"
    And "beta" joins the group "auditors" with the mailbox "audit"
    Then the members of the group "workers" on "alpha" are "alpha/jobs, beta/jobs" within 3000 ms
    And the members of the group "workers" on "beta" are "alpha/jobs, beta/jobs" within 3000 ms
    And the members of the group "auditors" on "alpha" are "beta/audit" within 3000 ms
    And the members of the group "nobody" on "alpha" are "" within 100 ms

  Scenario: A node that connects later is told the members
    Given the node "alpha" starts with the cookie "the-cookie-of-the-cluster"
    And "alpha" has the mailbox "jobs"
    And "alpha" joins the group "workers" with the mailbox "jobs"
    When the node "beta" starts with the cookie "the-cookie-of-the-cluster" and dials "alpha"
    Then the members of the group "workers" on "beta" are "alpha/jobs" within 5000 ms

  Scenario: A member that leaves is gone for the peers
    Given the node "alpha" starts with the cookie "the-cookie-of-the-cluster"
    And the node "beta" starts with the cookie "the-cookie-of-the-cluster" and dials "alpha"
    And "alpha" has the mailbox "jobs"
    And "alpha" joins the group "workers" with the mailbox "jobs"
    And the members of the group "workers" on "beta" are "alpha/jobs" within 5000 ms
    When "alpha" leaves the group "workers" with the mailbox "jobs"
    Then the members of the group "workers" on "beta" are "" within 3000 ms
    And the members of the group "workers" on "alpha" are "" within 3000 ms

  Scenario: A mailbox that is unregistered leaves its groups
    Given the node "alpha" starts with the cookie "the-cookie-of-the-cluster"
    And the node "beta" starts with the cookie "the-cookie-of-the-cluster" and dials "alpha"
    And "alpha" has the mailbox "jobs"
    And "alpha" has the mailbox "audit"
    And "alpha" joins the group "workers" with the mailbox "jobs"
    And "alpha" joins the group "auditors" with the mailbox "jobs"
    And "alpha" joins the group "workers" with the mailbox "audit"
    And the members of the group "workers" on "beta" are "alpha/audit, alpha/jobs" within 5000 ms
    When "alpha" unregisters the mailbox "jobs"
    Then the members of the group "workers" on "beta" are "alpha/audit" within 3000 ms
    And the members of the group "auditors" on "beta" are "" within 3000 ms
    And the members of the group "workers" on "alpha" are "alpha/audit" within 100 ms

  Scenario: A peer with a smaller frame limit is sent no frame over it, and the link stays
    Given the node "alpha" starts with the cookie "the-cookie-of-the-cluster"
    And the node "beta" starts with the cookie "the-cookie-of-the-cluster", dials "alpha" and has a frame limit of 256 bytes
    And "alpha" has the peers "beta" within 5000 ms
    And "alpha" has the mailbox "jobs"
    And "beta" has the mailbox "jobs"
    And "beta" joins the group "workers" with the mailbox "jobs"
    When "alpha" sends "beta" a message of 1000 bytes in the mailbox "jobs" and it fails with "cluster.too_large"
    And "alpha" joins a group of a name of 240 bytes with the mailbox "jobs"
    And "alpha" joins the group "workers" with the mailbox "jobs"
    Then "alpha" still has the peers "beta" 1000 ms later
    And "alpha" sends "beta" the job 5 named "small" in the mailbox "jobs"
    And the mailbox "jobs" of "beta" has received within 3000 ms:
      | job 5 small from alpha |
    And the members of the group "workers" on "beta" are "beta/jobs" within 100 ms
    And the members of the group "workers" on "alpha" are "alpha/jobs, beta/jobs" within 3000 ms

  Scenario: Groups over the frame limit of a peer that links are not said, and the link comes up
    Given the node "alpha" starts with the cookie "the-cookie-of-the-cluster"
    And "alpha" has the mailbox "jobs"
    And "alpha" joins a group of a name of 240 bytes with the mailbox "jobs"
    And "alpha" joins the group "workers" with the mailbox "jobs"
    When the node "beta" starts with the cookie "the-cookie-of-the-cluster", dials "alpha" and has a frame limit of 256 bytes
    Then "alpha" has the peers "beta" within 5000 ms
    And "beta" has the peers "alpha" within 5000 ms
    And "alpha" has dropped 1 messages within 3000 ms
    And the members of the group "workers" on "beta" are "" within 100 ms
    And "beta" still has the peers "alpha" 500 ms later

  Scenario: The members of a node that goes down are gone
    Given the node "alpha" starts with the cookie "the-cookie-of-the-cluster"
    And the node "beta" starts with the cookie "the-cookie-of-the-cluster" and dials "alpha"
    And "alpha" has the mailbox "jobs"
    And "alpha" joins the group "workers" with the mailbox "jobs"
    And the members of the group "workers" on "beta" are "alpha/jobs" within 5000 ms
    When the node "alpha" stops
    Then the members of the group "workers" on "beta" are "" within 3000 ms

  Scenario: A node that comes back with the same name says its new members
    Given the node "alpha" starts with the cookie "the-cookie-of-the-cluster"
    And the node "beta" starts with the cookie "the-cookie-of-the-cluster" and dials "alpha"
    And "beta" has the mailbox "jobs"
    And "beta" joins the group "workers" with the mailbox "jobs"
    And the members of the group "workers" on "alpha" are "beta/jobs" within 5000 ms
    When the node "beta" stops
    And the members of the group "workers" on "alpha" are "" within 3000 ms
    And the node "beta" starts again on the port of its first run with the cookie "the-cookie-of-the-cluster" and dials "alpha"
    And "beta" has the mailbox "audit"
    And "beta" joins the group "auditors" with the mailbox "audit"
    Then the members of the group "auditors" on "alpha" are "beta/audit" within 5000 ms
    And the members of the group "workers" on "alpha" are "" within 100 ms

  Scenario: A mailbox that is not registered cannot join
    Given the node "alpha" starts with the cookie "the-cookie-of-the-cluster"
    Then "alpha" joins the group "workers" with the mailbox "nowhere" and it fails with "cluster.argument"

  Scenario: A message to a group reaches each member
    Given the node "alpha" starts with the cookie "the-cookie-of-the-cluster"
    And the node "beta" starts with the cookie "the-cookie-of-the-cluster" and dials "alpha"
    And "alpha" has the mailbox "jobs"
    And "beta" has the mailbox "jobs"
    And "alpha" joins the group "workers" with the mailbox "jobs"
    And "beta" joins the group "workers" with the mailbox "jobs"
    And the members of the group "workers" on "alpha" are "alpha/jobs, beta/jobs" within 5000 ms
    When "alpha" sends the group "workers" the job 7 named "compile" and it reaches 2 members
    Then the mailbox "jobs" of "alpha" has received within 3000 ms:
      | job 7 compile from alpha |
    And the mailbox "jobs" of "beta" has received within 3000 ms:
      | job 7 compile from alpha |

  Scenario: A member of a node that is down is not reached
    Given the node "alpha" starts with the cookie "the-cookie-of-the-cluster"
    And the node "beta" starts with the cookie "the-cookie-of-the-cluster" and dials "alpha"
    And "alpha" has the mailbox "jobs"
    And "beta" has the mailbox "jobs"
    And "alpha" joins the group "workers" with the mailbox "jobs"
    And "beta" joins the group "workers" with the mailbox "jobs"
    And the members of the group "workers" on "alpha" are "alpha/jobs, beta/jobs" within 5000 ms
    When the node "beta" stops
    And the members of the group "workers" on "alpha" are "alpha/jobs" within 3000 ms
    Then "alpha" sends the group "workers" the job 1 named "alone" and it reaches 1 members

  Scenario: A group with no members is reached by nobody
    Given the node "alpha" starts with the cookie "the-cookie-of-the-cluster"
    Then "alpha" sends the group "nobody" the job 1 named "nowhere" and it reaches 0 members

  Scenario: A message over the limit of the frame is sent to nobody
    Given the node "alpha" starts with the cookie "the-cookie-of-the-cluster"
    And the node "beta" starts with the cookie "the-cookie-of-the-cluster" and dials "alpha"
    And "beta" has the mailbox "jobs"
    And "beta" joins the group "workers" with the mailbox "jobs"
    And the members of the group "workers" on "alpha" are "beta/jobs" within 5000 ms
    Then "alpha" sends the group "workers" a message of 2000000 bytes and it fails with "cluster.too_large"
    And "alpha" has the peers "beta" within 500 ms
    When "alpha" sends the group "workers" the job 7 named "compile" and it reaches 1 members
    Then the mailbox "jobs" of "beta" has received within 3000 ms:
      | job 7 compile from alpha |
