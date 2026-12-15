Feature: Reading and writing CSV
  The fixed cases follow RFC 4180. In a table, {CRLF}, {LF}, {TAB} and {Q} stand for a CRLF, a LF, a tab and a quote;
  the rows are JSON.

  Scenario: Rows, quotes and line breaks are read
    Then csv reads these texts:
      | text                       | rows                              |
      | a,b{CRLF}c,d{CRLF}             | [["a","b"],["c","d"]]             |
      | a,b{LF}c,d                   | [["a","b"],["c","d"]]             |
      | a,,c{CRLF}                   | [["a","","c"]]                    |
      | a,                         | [["a",""]]                        |
      | {Q}a,b{Q},c                  | [["a,b","c"]]                     |
      | {Q}a{Q}{Q}b{Q},c               | [["a{Q}b","c"]]                    |
      | {Q}line 1{CRLF}line 2{Q},x{CRLF} | [["line 1{CRLF}line 2","x"]]        |
      | {Q}{Q}                       | [[""]]                            |
      | {CRLF}                       | [[""]]                            |
      | é,✓{CRLF}                    | [["é","✓"]]                       |
      |                            | []                                |
      | {BOM}name,age{CRLF}ann,31  | [["name","age"],["ann","31"]]     |
      | a{CR}b                     | [["a{CR}b"]]                      |
      | {Q}a{Q},{Q}b{Q}            | [["a","b"]]                       |
      | a,b{LF}c,d{LF}             | [["a","b"],["c","d"]]             |
      | a,b{CRLF}c,d               | [["a","b"],["c","d"]]             |

  Scenario: A text that is not CSV is refused with its line
    Then csv refuses these texts as "csv.malformed":
      | text                  | line |
      | a,{Q}b{CRLF}             | 1    |
      | a{CRLF}b,{Q}c{CRLF}d       | 2    |
      | {Q}a{Q}b                | 1    |
      | a,b{Q}c                | 1    |
      | x{CRLF}{Q}a{Q}{Q}b{CRLF}y    | 2    |
      | {Q}a{Q}{CR}b          | 1    |

  Scenario: Another separator is read and written
    Then csv reads these texts with the separator ";":
      | text            | rows                |
      | a;b,c{CRLF}1;2{CRLF} | [["a","b,c"],["1","2"]] |
    And csv writes these rows with the separator "{TAB}":
      | rows                    | text              |
      | [["a b","c{TAB}d"]]        | a b{TAB}{Q}c{TAB}d{Q}{CRLF} |
    And csv writes these rows with the separator ";":
      | rows                    | text              |
      | [["a;b","c,d"],["x",""]] | {Q}a;b{Q};c,d{CRLF}x;{CRLF} |

  Scenario: A bad separator is invalid
    Then csv refuses these separators:
      | separator |
      | ab        |
      | {Q}        |
      | {LF}        |

  Scenario: Rows are written with the quotes they need
    Then csv writes these rows:
      | rows                          | text                      |
      | [["a","b"],["c","d"]]         | a,b{CRLF}c,d{CRLF}            |
      | [["a,b","c{Q}d","e{LF}f"]]       | {Q}a,b{Q},{Q}c{Q}{Q}d{Q},{Q}e{LF}f{Q}{CRLF} |
      | [[""]]                        | {Q}{Q}{CRLF}                  |
      | [["",""]]                     | ,{CRLF}                     |
      | [["a b"," ","é"]]             | a b, ,é{CRLF}               |
      | [["a{CR}b"]]                   | {Q}a{CR}b{Q}{CRLF}               |
      | [["a{TAB}b","c;d"]]            | a{TAB}b,c;d{CRLF}                |
      | []                            |                           |

  Scenario: Rows as maps use the header
    Then csv reads these texts as maps:
      | text                                | maps                                              |
      | name,age{CRLF}ann,31{CRLF}bob,{CRLF}       | [{"name":"ann","age":"31"},{"name":"bob","age":""}] |
      |                                     | []                                                |
      | a{CRLF}                              | []                                                |
    And csv reads these texts as maps:
      | text                         | maps                                         |
      | a,b{CRLF}1,2{CRLF}{CRLF}       | [{"a":"1","b":"2"}]                          |
      | a{CRLF}1{CRLF}{CRLF}2          | [{"a":"1"},{"a":""},{"a":"2"}]               |
    And csv refuses these texts as maps:
      | text           | kind          |
      | a,b{CRLF}1{CRLF}    | csv.malformed |
      | a,a{CRLF}1,2{CRLF}  | csv.malformed |
    And csv writes these maps:
      | header   | maps                                                   | text                      |
      | name,age | [{"age":"31","name":"ann","extra":"x"},{"name":"bob"}] | name,age{CRLF}ann,31{CRLF}bob,{CRLF} |

  Scenario: Rows as records use the names of the fields
    Then csv reads these texts as records:
      | text                                          | records                                                               |
      | name,age,nick{CRLF}ann,31,bo{CRLF}cy,7,{CRLF} | [{"name":"ann","age":31,"nick":"bo"},{"name":"cy","age":7,"nick":""}] |
      | age,name{CRLF}5,{Q}x,y{Q}{CRLF}               | [{"name":"x,y","age":5}]                                              |
      | name,age,extra{CRLF}ann,31,z{CRLF}            | [{"name":"ann","age":31}]                                             |
      | name,age{CRLF}                                | []                                                                    |
    And csv refuses these texts as records naming a row:
      | text                                 | kind          | row |
      | name,age{CRLF}ann,31{CRLF}bo,x{CRLF} | csv.malformed | 3   |
      | name{CRLF}ann{CRLF}                  | csv.malformed | 2   |
      | name,age{CRLF}ann,{CRLF}             | csv.malformed | 2   |

  Scenario: A row is numbered as the maps number it, a blank line counting
    Then csv refuses these texts as records naming a row:
      | text                                       | kind          | row |
      | name,age{CRLF}ann,31{CRLF}{CRLF}bo,x{CRLF} | csv.malformed | 4   |
      | name,age{CRLF}{CRLF}{CRLF}bo,x{CRLF}       | csv.malformed | 4   |
    And csv reads these texts as records:
      | text                                       | records                                         |
      | name,age{CRLF}ann,31{CRLF}{CRLF}bo,7{CRLF} | [{"name":"ann","age":31},{"name":"bo","age":7}] |

  Scenario: Records are written with a header and read back
    Then csv writes these records:
      | records                                                  | text                                             |
      | [{"name":"a,b","age":3},{"name":"c","age":4,"nick":"x"}] | name,age,nick{CRLF}{Q}a,b{Q},3,{CRLF}c,4,x{CRLF} |
      | []                                                       | name,age,nick{CRLF}                              |
    And csv writes these records and reads them back:
      | records                                                                      |
      | [{"name":"a{Q}b","age":-3,"nick":"x"},{"name":"c{LF}d","age":0,"nick":"é,"}] |
      | []                                                                           |
    And csv writes these records and reads them back as these records:
      | records                | back                             |
      | [{"name":"a","age":1}] | [{"name":"a","age":1,"nick":""}] |

  Scenario: Each row has the offset where it starts
    Then csv reads these texts with offsets:
      | text                                      | offsets    |
      | a,b{CRLF}c,d{CRLF}                        | [0,5]      |
      | a,b{LF}c,d                                | [0,4]      |
      | a,{Q}x{LF}y{Q}{CRLF}b,{Q}z{Q}{CRLF}last   | [0,9,16]   |
      | {BOM}n,a{CRLF}x,é{CRLF}y,1                | [3,8,14]   |
      | name,age{CRLF}ann,31{CRLF}bob,7           | [0,10,18]  |
      | a{LF}{LF}b                                | [0,2,3]    |
      | a{LF}{BOM}b                               | [0,2]      |
      |                                           | []         |

  Scenario: A read resumes at the offset of any row
    Then csv resumes these texts at the offset of each row:
      | text                                      |
      | a,b{CRLF}c,d{CRLF}                        |
      | a,{Q}x{LF}y{Q}{CRLF}b,{Q}z{Q}{CRLF}last   |
      | {BOM}n,a{CRLF}x,é{CRLF}y,1                |
      | a{LF}{BOM}b{LF}{LF}{Q}{Q}{Q}{Q}{LF}c     |
      | name,age{CRLF}ann,31{CRLF}bob,7           |

  Scenario: A reader starts at a row that is not the first
    Then csv refuses these reader starts:
      | offset           | line             |
      | -1               | 1                |
      | 0                | 0                |
      | 9007199254740993 | 1                |
      | 0                | 9007199254740993 |

  Scenario: Rows read after a header are records
    Then csv reads these rows after a header as records:
      | header        | rows                        | first | records                                               |
      | name,age,nick | [["ann","31","bo"]]         | 2     | [{"name":"ann","age":31,"nick":"bo"}]                 |
      | age,name      | [["5","x"],[""],["6","y"]]  | 2     | [{"name":"x","age":5},{"name":"y","age":6}]           |
      | name,age      | []                          | 2     | []                                                    |
    And csv refuses these rows after a header as records naming a row:
      | header   | rows                          | first | row |
      | name,age | [["ann","31"],["bo","x"]]     | 2     | 3   |
      | name,age | [["bo","x"]]                  | 40    | 40  |
      | name,age | [["ann"]]                     | 2     | 2   |
      | name,age | [["a","1"],[""],["b"]]        | 7     | 9   |

  Scenario: A read from an offset fails as the whole text does, at the line it was given
    Then csv refuses these texts from an offset at a line:
      | text                   | offset | line | kind          | error line |
      | a,b{CRLF}c,{Q}d{CRLF}e | 5      | 2    | csv.malformed | 2          |
      | x{CRLF}y,z{Q}w         | 3      | 5    | csv.malformed | 5          |
      | a{CRLF}b{CRLF}{Q}c{Q}d | 6      | 9    | csv.malformed | 9          |
