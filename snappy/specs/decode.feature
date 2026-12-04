Feature: Decoding a raw Snappy block
  The blocks are written from the format description (google/snappy format_description.txt). The literals of 60 bytes
  and more, the copies that reach back past 65535 bytes and the blocks the codec writes are in test/snappy_test.agc.

  Scenario: Literals and the empty block
    Then the codec reads these blocks:
      | block      | data |
      | 00         | -    |
      | 010061     | 61   |
      | 01f4000061 | 61   |
      | 01f800000061 | 61 |
      | 01fc0000000061 | 61 |

  Scenario: Every copy kind, and overlapping copies
    Then the codec reads these blocks:
      | block              | data                           |
      | 080c616263640104   | 6162636461626364               |
      | 0f0c616263641d04   | 616263646162636461626364616263 |
      | 060061120100       | 616161616161                   |
      | 080461621702000000 | 6162616261626162               |

  Scenario: Malformed blocks are refused with the malformed kind
    Then the codec refuses these blocks:
      | block        |
      | -            |
      | 80           |
      | 8080808010   |
      | 808080808000 |
      | ffffffff0f   |
      | 0a           |
      | 0500610100   |
      | 0500610102   |
      | 040102       |
      | 0100610062   |
      | 030061       |
      | 051061       |
      | 01f0         |
      | 0500610201   |
      | 050061030100 |
      | 0200610101   |
