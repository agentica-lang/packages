Feature: Reading a CSV file as a stream
  The rows come from a file, a chunk at a time, as `Csv.parse_offsets` gives them for the whole text. In a table,
  {CRLF}, {LF}, {Q} and {BOM} stand for a CRLF, a LF, a quote and a byte order mark; a chunk size of 1 cuts every
  multibyte character and every CRLF.

  Scenario: A stream gives the rows of the whole file at any chunk size
    Then csv streams these files as the whole text reads, at these chunk sizes:
      | text                                     | sizes         |
      | a,b{CRLF}c,d{CRLF}                       | 1 2 3 5 65536 |
      | a,b{LF}c,d                               | 1 2 3 5 65536 |
      | é,✓{CRLF}😀,x{CRLF}last                  | 1 2 3 4 7 65536 |
      | a,{Q}x{LF}y{Q}{CRLF}b,{Q}z{Q}{Q}{Q}{CRLF}last | 1 2 3 5 65536 |
      | {BOM}n,a{CRLF}x,é{CRLF}y,1               | 1 2 3 5 65536 |
      | a{LF}{LF}b                               | 1 2 65536     |
      | {Q}{Q}                                   | 1 2 65536     |
      |                                          | 1 65536       |

  Scenario: A stream resumes at the offset of any row
    Then csv streams these files from the offset of each row:
      | text                                     | sizes     |
      | a,b{CRLF}c,d{CRLF}                       | 1 3 65536 |
      | a,{Q}x{LF}y{Q}{CRLF}b,{Q}z{Q}{CRLF}last  | 1 3 65536 |
      | {BOM}n,a{CRLF}x,é{CRLF}y,1               | 1 3 65536 |
      | é,✓{CRLF}😀,x{CRLF}last                  | 1 2 65536 |

  Scenario: A stream that stops early does not read the rest of the file
    Then csv streams the first rows of these files and stops there:
      | text                           | chunk | count | bad row at |
      | a,b{LF}c,d{LF}e,f{LF}g,{Q}h    | 4     | 2     | 12         |
      | a{CRLF}b{CRLF}c{CRLF}d{CRLF}e,{Q}f | 3     | 1     | 12         |

  Scenario: A bad row ends the stream after the rows before it
    Then csv streams these files up to a bad row, then fails:
      | text                           | chunk | kind          | line | resume at |
      | a,b{LF}c,d{LF}e,{Q}f{LF}g,h    | 1     | csv.malformed | 3    | 8         |
      | a,b{LF}c,d{LF}e,{Q}f{LF}g,h    | 65536 | csv.malformed | 3    | 8         |
      | a,b{LF}c{Q}d{LF}e,f            | 2     | csv.malformed | 2    | 4         |
      | a,{Q}x{Q}y{CRLF}b,c            | 3     | csv.malformed | 1    | 0         |
      | é,b{LF}c,{Q}d{LF}e,f{LF}g      | 65536 | csv.malformed | 2    | 5         |

  Scenario: A stream that cannot start fails with an error
    Then csv refuses to stream these files:
      | file    | from | separator | chunk   | kind          |
      | missing | 0    | ,         | 65536   | io.not_found  |
      | there   | -1   | ,         | 65536   | csv.invalid   |
      | there   | 0    | ab        | 65536   | csv.invalid   |
      | there   | 0    | ,         | 0       | csv.invalid   |
      | there   | 0    | ,         | 1048577 | csv.invalid   |

  Scenario: Records read from a file come back with their offsets
    Then csv streams these records written to files:
      | records                                                                       | sizes     |
      | [{"name":"a,b","age":1,"nick":"x"},{"name":"c","age":-4,"nick":"y"}]          | 1 3 65536 |
      | [{"name":"a{Q}b","age":0,"nick":"é✓"},{"name":"c{LF}d","age":7,"nick":"😀"}] | 1 2 65536 |
      | []                                                                            | 1 65536   |

  Scenario: A record that does not fit, or a file with no header, fails with its row
    Then csv refuses to stream these files as records:
      | text                                         | from | first | chunk | row |
      | name,age,nick{CRLF}a,1,x{CRLF}b,y,z          | 0    | 2     | 3     | 3   |
      | name,age,nick{CRLF}a,1,x{CRLF}b,y,z          | 22   | 3     | 65536 | 3   |
      | name,age,nick{CRLF}a,1,x{CRLF}b,y,z          | 22   | 40    | 65536 | 40  |
      | name,age,nick{CRLF}a,1                       | 0    | 2     | 1     | 2   |
      |                                              | 0    | 2     | 65536 |     |
      | name,name{CRLF}a,b                           | 0    | 2     | 65536 |     |
