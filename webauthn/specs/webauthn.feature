Feature: Passkey registration and authentication
  A relying party runs WebAuthn registration and authentication ceremonies over `webauthn-rs`, storing only JSON
  state and passkeys between calls.

  Scenario: Registering and authenticating a passkey with a software authenticator
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    When I register a passkey for user "alice" named "Alice"
    Then registration succeeds and returns a passkey with a credential id
    When I authenticate with the registered passkey
    Then authentication succeeds with the same credential id and user verification

  Scenario: Registration can exclude an existing passkey
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    And a registered passkey for user "alice" named "Alice"
    When I start a second registration for user "alice" excluding the registered passkey
    Then the registration options exclude the registered credential id

  Scenario: Wrong origin is refused
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://sub.example.com"
    When I register a passkey for user "alice" named "Alice"
    Then the ceremony fails

  Scenario: Wrong RP id is refused
    Given a relying party "other.com" at "https://example.com" named "Example"
    When I start registration for user "alice" named "Alice"
    Then the ceremony fails

  Scenario: Reused or mismatched ceremony challenge is refused
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    And a registered passkey for user "alice" named "Alice"
    When I authenticate with a mismatched ceremony state
    Then the ceremony fails

  Scenario: Bad signature is refused
    Given a relying party "example.com" at "https://example.com" named "Example"
    And a software authenticator for "https://example.com"
    And a registered passkey for user "alice" named "Alice"
    When I authenticate with a tampered signature
    Then the ceremony fails
