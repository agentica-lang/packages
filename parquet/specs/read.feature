Feature: reading the rows of a Parquet file
  The fixtures in specs/fixtures are written by make_fixtures.py with pyarrow. The rows of the fixtures of one table are in one .json.

  Scenario Outline: a fixture reads as the rows that pyarrow wrote
    Then the rows of the fixture "<name>" are the rows of "<rows>.json"

    Examples:
      | name                    | rows     |
      | plain_required          | kinds    |
      | kinds_dictionary_snappy | kinds    |
      | kinds_v2_gzip           | kinds    |
      | pages_v1                | pages    |
      | pages_v2_snappy         | pages    |
      | pages_dictionary        | pages    |
      | nulls_plain             | nulls    |
      | nulls_dictionary        | nulls    |
      | nulls_snappy            | nulls    |
      | nulls_gzip              | nulls    |
      | nulls_v2_snappy         | nulls    |
      | nulls_v2_plain          | nulls    |
      | runs_dictionary         | runs_dictionary |
      | row_groups              | row_groups |
      | empty                   | empty    |
      | gzip_nulls_v2           | gzip_nulls_v2 |
      | uint32                  | uint32   |
      | special_floats          | special_floats |

  Scenario: the schema and the row count come from the footer
    Then the schema of the fixture "nulls_plain" is:
      | name | kind   | nullable |
      | name | String | true     |
      | num  | Int64  | true     |
      | flag | Boolean | true    |
    And the row count of the fixture "row_groups" is 7

  Scenario: a column keeps NaN and the infinities, which rows write as null
    Then the column "x" of the fixture "special_floats" keeps NaN and the infinities

  Scenario Outline: a feature this package does not read is refused as unsupported
    Then the fixture "<name>" is refused as "parquet.unsupported"

    Examples:
      | name   |
      | nested |
      | int96  |
      | delta  |
      | uint64 |
      | codec_zstd |
      | codec_lz4  |

  Scenario Outline: a truncated or damaged file is refused as malformed
    Then the fixture "plain_required" keeping its first <kept> bytes is refused as "parquet.malformed"

    Examples:
      | kept |
      | 0    |
      | 11   |

  Scenario Outline: a file whose footer or page header lies is refused as malformed
    Then the fixture "<name>" is refused as "parquet.malformed"

    Examples:
      | name                      |
      | damaged_magic             |
      | damaged_footer_past_start |
      | damaged_page_offset       |
      | damaged_chunk_size        |
      | damaged_value_count       |
      | damaged_page_compressed   |
      | damaged_page_size         |
      | damaged_page_count        |

  Scenario: a footer length that is wrong but inside the file is refused as malformed
    Then the fixture "plain_required" with the byte 8 from its end set to 255 is refused as "parquet.malformed"

  Scenario: a wrong end magic is refused as malformed
    Then the fixture "plain_required" with the byte 1 from its end set to 88 is refused as "parquet.malformed"

  Scenario: every kind of value is named in the schema
    Then the schema of the fixture "plain_required" is:
      | name   | kind           | nullable |
      | id     | Int64          | false    |
      | small  | Int32          | false    |
      | ratio  | Double         | false    |
      | single | Float          | false    |
      | name   | String         | false    |
      | flag   | Boolean        | false    |
      | raw    | Binary         | false    |
      | fixed  | FixedBinary(3) | false    |

  Scenario: a bad request is invalid
    Then reading the column "nope" of the fixture "row_groups" is refused as "parquet.invalid"
    And reading -1 rows of the fixture "row_groups" is refused as "parquet.invalid"

  Scenario Outline: a limit across row groups keeps the first rows
    Then reading <limit> rows of the fixture "row_groups" gives <rows> rows

    Examples:
      | limit | rows |
      | 2     | 2    |
      | 3     | 3    |
      | 4     | 4    |
      | 100   | 7    |

  Scenario: a gzip page over a megabyte is read whole
    Then the column "s" of the fixture "gzip_big" has texts of 400000 bytes each, 3 of them
