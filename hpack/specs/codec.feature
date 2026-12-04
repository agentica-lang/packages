Feature: HPACK header blocks

  Scenario Outline: Request sequence with <encoding> encoding
    Then the decoder processes these operations:
      | block   | expected         |
      | <first> | :method=GET, a=1 |
      | be      | a=1              |

    Examples:
      | encoding | first        |
      | raw      | 824001610131 |
      | Huffman  | 8240811f810f |

  Scenario: Dynamic table eviction and atomic failure
    Given a decoder table limit of 34
    Then the decoder processes these operations:
      | block          | expected    |
      | 3f034001610162 | a=b         |
      | 7e016380       | hpack.index |
      | be             | a=b         |
      | 7e0163be       | a=c, a=c    |
      | bf             | hpack.index |

  Scenario Outline: Malformed input and exceeded limits return codec errors
    Then decoding "<block>" with header list limit <budget> fails with "<kind>"

    Examples:
      | budget | block  | kind                   |
      | 65536  | ff     | hpack.truncated        |
      | 65536  | 028100 | hpack.huffman          |
      | 41     | 82     | hpack.header_list_size |
      | 65536  | 3fe21f | hpack.table_size       |

  Scenario: Invalid decoder table limit is rejected
    Then setting a decoder table limit of -1 fails with "hpack.limit"

  Scenario: Encoder preserves order, duplicates, and never-indexed fields
    When the encoder writes:
      | name     | value  | never_indexed |
      | :method  | GET    | false         |
      | :path    | /a     | false         |
      | x        | 1      | false         |
      | x        | 1      | false         |
      | password | secret | true          |
    Then the encoded block round-trips to the same headers
