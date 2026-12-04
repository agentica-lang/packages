Feature: Multipart uploads
  A file bigger than one request goes in parts, which S3 joins when the upload completes. Every part but the last must be
  5 MiB or more.

  Scenario: Regular and presigned parts can be listed and completed, or an upload can be aborted
    Given an S3 server
    And a file "first" of 5242880 bytes
    And a file "last" of 257 bytes
    When I start a multipart upload of "multi/two.bin"
    And I upload part 1 through a presigned URL from the file "first"
    And I upload part 2 from the file "last"
    Then the parts of the upload are "1:5242880,2:257"
    When I complete the upload of "multi/two.bin"
    Then the etag of "multi/two.bin" ends with "-2\""
    When I start a multipart upload of "multi/gone.bin"
    And I upload part 1 from the file "first"
    And I abort the upload of "multi/gone.bin"
    Then the upload of "multi/gone.bin" is gone

  Scenario: Completion refuses an undersized part before the last one
    Given an S3 server
    And a file "small" of 1023 bytes
    When I start a multipart upload of "multi/small.bin"
    And I upload part 1 from the file "small"
    And I upload part 2 from the file "small"
    Then completing the upload of "multi/small.bin" fails with "s3.entity_too_small" and status 400

  Scenario: A file bigger than a part is split into parts, and a small one is not
    Given an S3 server
    And a file "large" of 10485761 bytes
    And a file "tiny" of 257 bytes
    When I upload the file "large" as "multi/large.bin" in parts of 5242880 bytes
    And I upload the file "tiny" as "multi/tiny.bin" in parts of 5242880 bytes
    Then the object "multi/large.bin" has the bytes of the file "large"
    And the etag of "multi/large.bin" ends with "-3\""
    And the object "multi/tiny.bin" has the bytes of the file "tiny"

  Scenario: A small file goes in one request, and a failed part aborts the upload
    Given a stub S3 server
    And a file "tiny" of 257 bytes
    And a file "two" of 5242881 bytes
    When I upload the file "tiny" as "multi/tiny.bin" in parts of 5242880 bytes
    Then the server saw one PUT for "multi/tiny.bin"
    And uploading the file "two" as "fail-part-2/two.bin" in parts of 5242880 bytes fails with "s3.internal_error" and status 500
    And the server saw the upload of "fail-part-2/two.bin" aborted
