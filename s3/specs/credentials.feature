Feature: Credentials
  The client reports the S3 error code and HTTP status when a request is refused. The stub scripts the errors that a
  real server would give for a wrong signature or another bucket, and a real server checks the signatures.

  Scenario Outline: A scripted refusal carries the S3 error kind and status
    Given a stub S3 server
    And the client uses the bucket "<bucket>"
    Then putting "<key>" fails with "<kind>" and status <status>

    Examples:
      | bucket    | key            | kind                        | status |
      | photos    | fail-signature | s3.signature_does_not_match | 403    |
      | elsewhere | k              | s3.no_such_bucket           | 404    |

  Scenario: An unknown access key is refused
    Given an S3 server
    And the client uses the access key "AKIDNOBODY"
    Then putting "k" is refused as an unknown access key

  Scenario: A real server refuses a signature made with a wrong secret
    Given a real S3 server
    And the client uses the secret key "not the secret"
    Then putting "k" fails with "s3.signature_does_not_match" and status 403
