Feature: Credentials
  The client reports the S3 error code and HTTP status when a request is refused.

  Scenario Outline: A refused request carries the S3 error kind and status
    Given an S3 server
    And the client uses the access key "<access key>"
    And the client uses the bucket "<bucket>"
    Then putting "<key>" fails with "<kind>" and status <status>

    Examples:
      | access key      | bucket    | key            | kind                        | status |
      | fake-access-key | photos    | fail-signature | s3.signature_does_not_match | 403    |
      | fake-access-key | elsewhere | k              | s3.no_such_bucket           | 404    |
      | AKIDNOBODY      | photos    | k              | s3.invalid_access_key_id    | 403    |
