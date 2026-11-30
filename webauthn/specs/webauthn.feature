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
