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
      | text                                 | chunk | max row  | kind          | names                    | resume at |
      | a,b{LF}c,d{LF}e,{Q}f{LF}g,h          | 1     | 16777216 | csv.malformed | line 3                   | 8         |
      | a,b{LF}c,d{LF}e,{Q}f{LF}g,h          | 65536 | 16777216 | csv.malformed | line 3                   | 8         |
      | a,b{LF}c{Q}d{LF}e,f                  | 2     | 16777216 | csv.malformed | line 2                   | 4         |
      | a,{Q}x{Q}y{CRLF}b,c                  | 3     | 16777216 | csv.malformed | line 1                   | 0         |
      | é,b{LF}c,{Q}d{LF}e,f{LF}g            | 65536 | 16777216 | csv.malformed | line 2                   | 5         |
      | a,b{LF}c,d{LF}{FF}{LF}               | 1     | 16777216 | csv.malformed | at byte 8                | 8         |
      | a,b{LF}c,d{LF}{FF}{LF}               | 65536 | 16777216 | csv.malformed | at byte 8                | 8         |
      | a,b{LF}é,{FF}{LF}x,y                 | 3     | 16777216 | csv.malformed | at byte 7                | 4         |
      | a,{Q}x{LF}{FF}{LF}y{Q}{LF}z,z        | 65536 | 16777216 | csv.malformed | at byte 5                | 0         |
      | a,b{LF}{C3}                          | 1     | 16777216 | csv.malformed | ends inside a character  | 4         |
      | a,b{LF}{C3}                          | 65536 | 16777216 | csv.malformed | ends inside a character  | 4         |
      | a,b{LF}c,{Q}xxxxxxxxxxxxxxxxxxxxxxxx | 4     | 16        | csv.malformed | longer than 16 bytes     | 4         |

  Scenario: A stream that cannot start fails with an error
    Then csv refuses to stream these files:
      | file      | from | separator | chunk   | timeout | max row  | kind          |
      | missing   | 0    | ,         | 65536   | 1000    | 16777216 | io.not_found  |
      | directory | 0    | ,         | 65536   | 1000    | 16777216 | csv.invalid   |
      | there     | -1   | ,         | 65536   | 1000    | 16777216 | csv.invalid   |
      | there     | 0    | ab        | 65536   | 1000    | 16777216 | csv.invalid   |
      | there     | 0    | ,         | 0       | 1000    | 16777216 | csv.invalid   |
      | there     | 0    | ,         | 262145  | 1000    | 16777216 | csv.invalid   |
      | there     | 0    | ,         | 65536   | 0       | 16777216 | csv.invalid   |
      | there     | 0    | ,         | 65536   | 1000    | 0        | csv.invalid   |

  Scenario: Records read from a file come back with their offsets
    Then csv streams these records written to files:
      | records                                                                       | sizes     |
      | [{"name":"a,b","age":1,"nick":"x"},{"name":"c","age":-4,"nick":"y"}]          | 1 3 65536 |
      | [{"name":"a{Q}b","age":0,"nick":"é✓"},{"name":"c{LF}d","age":7,"nick":"😀"}] | 1 2 65536 |
      | []                                                                            | 1 65536   |

  Scenario: Blank lines between records are skipped
    Then csv streams these files as records, skipping blank lines:
      | text                                                 | records                                                                       | offsets |
      | name,age,nick{CRLF}a,1,x{CRLF}{CRLF}b,2,y{CRLF}      | [{"name":"a","age":1,"nick":"x"},{"name":"b","age":2,"nick":"y"}]             | [15,24] |
      | name,age,nick{LF}{LF}{LF}a,1,x{LF}{LF}               | [{"name":"a","age":1,"nick":"x"}]                                             | [16]    |
    And csv streams a file of 3000 blank lines between two records:

  Scenario: A record that does not fit, or a file with no header, fails with its row
    Then csv refuses to stream these files as records:
      | text                                         | from | first | chunk | row | resume at | line | max row  | names  | kind          |
      | name,age,nick{CRLF}a,1,x{CRLF}b,y,z          | 0    | 2     | 3     | 3   | 22        | 1    | 16777216 |        | csv.malformed |
      | name,age,nick{CRLF}a,1,x{CRLF}b,y,z          | 22   | 3     | 65536 | 3   | 22        | 1    | 16777216 |        | csv.malformed |
      | name,age,nick{CRLF}a,1,x{CRLF}b,y,z          | 22   | 40    | 65536 | 40  | 22        | 1    | 16777216 |        | csv.malformed |
      | name,age,nick{CRLF}a,1                       | 0    | 2     | 1     | 2   | 15        | 1    | 16777216 |        | csv.malformed |
      |                                              | 0    | 2     | 65536 |     |           | 1    | 16777216 |        | csv.malformed |
      | name,name{CRLF}a,b                           | 0    | 2     | 65536 |     |           | 1    | 16777216 |        | csv.malformed |
      | name,name                                    | 0    | 2     | 65536 |     |           | 1    | 16777216 |        | csv.malformed |
      | name,age,nick{CRLF}a,1,x{CRLF}b,{Q}z         | 22   | 3     | 65536 |     | 22        | 7    | 16777216 | line 7 | csv.malformed |
      | name,age,nick{CRLF}a,1,x{CRLF}b,y,z          | 22   | 3     | 4     |     | 0         | 1    | 10       |        | csv.malformed |
      | name,age,nick{CRLF}a,1,x{CRLF}b,y,z          | 22   | 0     | 65536 |     |           | 1    | 16777216 |        | csv.invalid   |
      | name,age,nick{CRLF}a,1,x{CRLF}b,y,z          | 22   | 9007199254740993 | 65536 |  |    | 1    | 16777216 |        | csv.invalid   |

  Scenario: A file that is rewritten while it is read stops the stream
    Then csv stops streaming when the file is rewritten as:
      | rewritten                                       |
      | a,b{CRLF}                                       |
      | a,b{CRLF}c,d{CRLF}e,f{CRLF}g,h{CRLF}i,j{CRLF}  |
