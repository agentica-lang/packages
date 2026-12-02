Feature: Passkey registration and authentication
  A relying party runs WebAuthn registration and authentication ceremonies over `webauthn-rs`, storing only JSON
  state and passkeys between calls.

  Scenario: Registering and authenticating a passkey with a software authenticator
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    When I register a passkey for user "alice" named "Alice"
    Then registration succeeds and returns a passkey with a credential id
    When I authenticate with the registered passkey at counter 1
    Then authentication succeeds with the same credential id and user verification

  Scenario: Updating a passkey after authentication rejects replayed or lower counters
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    And a registered passkey for user "alice" named "Alice"
    When I authenticate with the registered passkey at counter 2
    And I update the stored passkey from the authentication outcome
    And I authenticate with the registered passkey at counter 2
    Then the ceremony fails

  Scenario: Registration can exclude an existing passkey
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    And a registered passkey for user "alice" named "Alice"
    When I start a second registration for user "alice" excluding the registered passkey
    Then the registration options exclude the registered credential id

  Scenario: Wrong origin is refused during registration
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://sub.example.com"
    When I register a passkey for user "alice" named "Alice"
    Then the ceremony fails

  Scenario: Wrong origin is refused during authentication
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    And a registered passkey for user "alice" named "Alice"
    When I authenticate from origin "https://sub.example.com"
    Then the ceremony fails

  Scenario: Mismatched RP id configuration is refused
    Given a relying party "other.com" at "https://example.com" named "Example"
    When I start registration for user "alice" named "Alice"
    Then the ceremony fails

  Scenario: Wrong RP id hash from authenticator is refused during registration
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    When I register a passkey with authenticator RP id "evil.com"
    Then the ceremony fails

  Scenario: Wrong RP id hash from authenticator is refused during authentication
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    And a registered passkey for user "alice" named "Alice"
    When I authenticate with authenticator RP id "evil.com"
    Then the ceremony fails

  Scenario: Mismatched ceremony challenge is refused
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    And a registered passkey for user "alice" named "Alice"
    When I authenticate with a mismatched ceremony state
    Then the ceremony fails

  Scenario: Bad signature from a different key is refused
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    And a registered passkey for user "alice" named "Alice"
    When I authenticate with a signature from a different key
    Then the ceremony fails

  Scenario: Starting registration with an invalid user UUID is refused
    Given a relying party "example.com" at "https://example.com" named "Example"
    When I start registration with user id "not-a-uuid" for "alice" named "Alice"
    Then the ceremony fails

  Scenario: Starting authentication with no passkeys is refused
    Given a relying party "example.com" at "https://example.com" named "Example"
    When I start authentication with no passkeys
    Then the ceremony fails

  Scenario Outline: Registration asks for a resident key as told
    Given a relying party "example.com" at "https://example.com" named "Example"
    When I start registration for user "alice" named "Alice" with resident key "<asked>"
    Then the registration options ask for resident key "<sent>" and require it: "<required>"

    Examples:
      | asked       | sent        | required |
      | default     | discouraged | false    |
      | preferred   | preferred   | false    |
      | required    | required    | true     |

  Scenario: Signing in with a discoverable passkey and no user name
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    And a registered discoverable passkey for user "alice" named "Alice"
    When I start a discoverable authentication
    Then the authentication options allow no credential and ask for conditional mediation
    When I answer the discoverable authentication at counter 1
    Then the assertion names the registered user and credential id
    When I finish the discoverable authentication as the stored owner
    Then authentication succeeds with the same credential id and user verification

  Scenario: A discoverable assertion without a user handle is refused
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    And a registered discoverable passkey for user "alice" named "Alice"
    When I start a discoverable authentication
    And I answer the discoverable authentication at counter 1 without a user handle
    And I identify the discoverable assertion
    Then the ceremony fails

  Scenario: A discoverable assertion without a user handle does not finish
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    And a registered discoverable passkey for user "alice" named "Alice"
    When I start a discoverable authentication
    And I answer the discoverable authentication at counter 1 without a user handle
    And I finish the discoverable authentication as the stored owner
    Then the ceremony fails

  Scenario: A discoverable assertion without user verification is refused
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    And a registered discoverable passkey for user "alice" named "Alice"
    When I start a discoverable authentication
    And I answer the discoverable authentication at counter 1 without user verification
    And I finish the discoverable authentication as the stored owner
    Then the ceremony fails

  Scenario: A discoverable assertion with the state of a listed ceremony is refused
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    And a registered discoverable passkey for user "alice" named "Alice"
    When I start a discoverable authentication
    And I answer the discoverable authentication at counter 1
    And I start an authentication with the registered passkey
    And I finish the discoverable authentication as the stored owner
    Then the ceremony fails

  Scenario: A discoverable assertion for another user is refused
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    And a registered discoverable passkey for user "alice" named "Alice"
    When I start a discoverable authentication
    And I answer the discoverable authentication at counter 1
    And I finish the discoverable authentication as another user
    Then the ceremony fails

  Scenario: A discoverable assertion that claims another user's handle is refused
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    And a registered discoverable passkey for user "alice" named "Alice"
    When I start a discoverable authentication
    And another user answers the discoverable authentication with the user handle of "alice"
    Then the ceremony fails

  Scenario: A discoverable assertion checked against another passkey is refused
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    And a registered discoverable passkey for user "alice" named "Alice"
    When I start a discoverable authentication
    And I answer the discoverable authentication at counter 1
    And I finish the discoverable authentication with another registered passkey
    Then the ceremony fails

  Scenario: A discoverable assertion with the state of another ceremony is refused
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    And a registered discoverable passkey for user "alice" named "Alice"
    When I start a discoverable authentication
    And I answer the discoverable authentication at counter 1
    And I start a discoverable authentication
    And I finish the discoverable authentication as the stored owner
    Then the ceremony fails

  Scenario: A discoverable assertion from another origin is refused
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    And a registered discoverable passkey for user "alice" named "Alice"
    When I start a discoverable authentication
    And I answer the discoverable authentication at counter 1 from origin "https://sub.example.com"
    And I finish the discoverable authentication as the stored owner
    Then the ceremony fails

  Scenario: A discoverable assertion that does not raise the counter is refused
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    And a registered discoverable passkey for user "alice" named "Alice"
    When I start a discoverable authentication
    And I answer the discoverable authentication at counter 2
    And I finish the discoverable authentication as the stored owner
    And I update the stored passkey from the authentication outcome
    And I start a discoverable authentication
    And I answer the discoverable authentication at counter 2
    And I finish the discoverable authentication as the stored owner
    Then the ceremony fails
