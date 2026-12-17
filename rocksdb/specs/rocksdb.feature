Feature: A store of keys and values on disk
  Keys and values are written in hex here. Each step opens the database of the scenario, does its work and closes it, so
  that every check reads what is on the disk.

  Background:
    Given an empty database

  Scenario: A value comes back byte by byte until its key is deleted
    When I put "00ff" as "0001fe"
    And I put "0a" as ""
    Then "00ff" holds "0001fe"
    And "0a" holds ""
    And "00" is missing
    When I delete "00ff"
    Then "00ff" is missing

  Scenario: A batch does its changes in order
    When I put "03" as "aa"
    And I write the batch
      | put    | 01 | aa |
      | put    | 01 | bb |
      | put    | 02 | aa |
      | delete | 02 |    |
      | delete | 03 |    |
    Then "01" holds "bb"
    And the pages of 10 with the prefix "" are "01"

  Scenario Outline: A scan gives the keys of a prefix in order, page by page
    When I put each of "ffff 02ff 01 0200 02 0201ff 03 ff"
    Then the pages of <limit> with the prefix "<prefix>" are "<pages>"

    Examples:
      | prefix | limit | pages                              |
      | 02     | 2     | 02 0200, 0201ff 02ff               |
      | ff     | 10    | ff ffff                            |
      | 04     | 10    |                                    |
      |        | 5     | 01 02 0200 0201ff 02ff, 03 ff ffff |

  Scenario: A page starts above a key that is not there, and never before its prefix
    When I put each of "01 0201 0205 03"
    Then the page of the prefix "02" after "0203" is "0205"
    And the page of the prefix "02" after "00" is "0201 0205"
    And a page of 0 entries fails as "rocksdb.invalid"

  Scenario: A page stops at 4 MiB, and a larger entry comes alone
    When I put 3 MiB in each of "01 02" and 5 MiB in "03"
    Then the pages of 10 with the prefix "" are "01, 02, 03"

  Scenario: A checkpoint opens as a database of its own
    When I put "01" as "aa"
    And I make a checkpoint "copy"
    And I put "01" as "bb"
    Then "01" holds "bb"
    And in the database "copy" "01" holds "aa"
    And a checkpoint "copy" fails as "rocksdb.invalid"
    And a checkpoint "main/copy" fails as "rocksdb.invalid"

  Scenario: A checkpoint never deletes the files that are where it is built
    Given a folder "copy.tmp" with the file "notes"
    Then a checkpoint "copy" fails as "rocksdb.invalid"
    And a checkpoint "copy//" fails as "rocksdb.invalid"
    And the folder "copy.tmp" still has the file "notes"

  Scenario Outline: A folder is open once at a time, whatever its name
    Then while the database is open, an open of it as "<name>" fails as "rocksdb.locked"

    Examples:
      | name                |
      | main                |
      | main/               |
      | other/../main       |
      | a link to the first |

  Scenario: A closed database refuses calls, and closing it again does nothing
    Then after two closes a get and a scan fail as "rocksdb.closed"

  Scenario: Closing waits for the calls of other tasks, whose next call fails
    When 4 tasks write until the database is closed
    Then each of them ended with "rocksdb.closed"

  Scenario: A database that its task does not close is closed when the task ends
    When a task opens the database "other", puts "01" as "aa" and ends
    Then in the database "other" "01" holds "aa"

  Scenario: A damaged database does not open
    When I put "01" as "aa"
    And the file "CURRENT" of the database is damaged
    Then an open of "main" fails as "rocksdb.corrupt"

  Scenario: A damaged table is an error, not a wrong value
    When I put "01" as "aa"
    And I put "02" as "aa"
    And the first bytes of each table are damaged
    Then reading "01" fails as "rocksdb.corrupt"

  Scenario: A database that lost its CURRENT file is not replaced by an empty one
    When I put "01" as "aa"
    And the file "CURRENT" of the database is lost
    Then an open of "main" fails as "rocksdb.corrupt"

  Scenario: A database that has only its tables is not replaced by an empty one
    When I put "01" as "aa"
    And I put "02" as "aa"
    And only the tables of the database are left
    Then an open of "main" fails as "rocksdb.corrupt"

  Scenario: An open that cannot work fails
    Then an open of a path under a file fails as "rocksdb.io"
    And an open with a NUL in its path fails as "rocksdb.invalid"

  Scenario: An open with too few file descriptors fails
    Then an open in a process with 20 free file descriptors fails as "rocksdb.io"

  Scenario: A process that is killed loses no acknowledged batch, and leaves none half done
    Given a process that writes batches of two keys to the database "killed"
    Then an open of "killed" fails as "rocksdb.locked"
    When I kill it after 200 batches
    Then "killed" holds both keys of each acknowledged batch, and no half batch
