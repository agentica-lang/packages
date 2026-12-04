Feature: Presigned URLs
  A client without credentials can use a presigned URL to read or write one key for a limited time.

  Scenario: A presigned GET gives the object with the download name that the URL asks for
    Given an S3 server
    When I put "reports/q3 ñ.pdf" with the text "the report"
    Then fetching a presigned URL for "reports/q3 ñ.pdf" gives "the report" and the disposition "attachment; filename=\"q3.pdf\""

  Scenario: Temporary credentials allow ordinary requests and presigned downloads
    Given an S3 server that needs the session token "temporary/token"
    When I put "reports/q3 ñ.pdf" with the text "the report"
    Then the object "reports/q3 ñ.pdf" reads as "the report"
    And fetching a presigned URL for "reports/q3 ñ.pdf" gives "the report" and the disposition "attachment; filename=\"q3.pdf\""
    When the client uses the session token "wrong"
    Then reading "reports/q3 ñ.pdf" fails with "s3.invalid_token" and status 403

  Scenario: A client uploads a file through a presigned PUT
    Given an S3 server
    And a file "upload.bin" of 257 bytes
    When I put the file "upload.bin" through a presigned URL for "uploads/put.bin"
    Then the object "uploads/put.bin" has the bytes of the file "upload.bin"

  Scenario: An expired presigned URL is refused
    Given an S3 server
    And I put "a" with the text "A"
    Then a presigned URL for "a" made 120 seconds ago for 60 seconds answers 403 with "AccessDenied"

  Scenario: A real server refuses a presigned URL that was changed
    Given a real S3 server
    And I put "a" with the text "A"
    Then a presigned URL for "a" that is changed to "b" answers 403 with "SignatureDoesNotMatch"
