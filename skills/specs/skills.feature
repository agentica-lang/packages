Feature: Reading dependency skills
  `cli.agc` lists and reads the Agent Skills (`skills/<name>/SKILL.md` and Markdown references) of a project's direct
  dependencies and workspace dependency members, using `agentica.lock`. Each scenario runs in a fresh folder with its
  own `XDG_CACHE_HOME` and `GIT_CONFIG_GLOBAL`, local git repositories and no network.

  Scenario: Git dependency with a subdir works end to end and stays cached without the remote
    Given a fresh workspace
    And a git repo "pkg" with tag "db-1.0.0" holding:
      | path                                | content                                             |
      | db/src/db.agc                       | def value() -> Int = 42                             |
      | db/skills/demo/SKILL.md             | ---\ndescription: A guide\n---\n# Hello\n           |
      | db/skills/demo/references/api.md    | # API\nMore text\n                                  |
      | db/skills/demo/run.sh               | ignored                                             |
      | db/SKILLS/upper/SKILL.md            | ---\ndescription: Ignored\n---\n# Upper\n           |
    And the project has the git dependency "db" from "pkg" tag "db-1.0.0" subdir "db"
    When I run skills with ""
    Then it exits with 0 and stdout is:
      """
      db@db-1.0.0  db  A guide
      """
    And the cache sits under agentica-skills and not under agentica
    When I run skills with "db"
    Then it exits with 0 and stdout is:
      """
      db@db-1.0.0
      ---
      description: A guide
      ---
      # Hello
      """
    When I run skills with "db references/api.md"
    Then it exits with 0 and stdout is:
      """
      db@db-1.0.0
      # API
      More text
      """
    When I run skills with "db references/api.md --json"
    Then it exits with 0 and json package 0 has selector "db/demo" file "references/api.md" and text includes "# API"
    When the git repo "pkg" is removed
    And I run skills with ""
    Then it exits with 0 and stdout is:
      """
      db@db-1.0.0  db  A guide
      """
    When I run skills with "db"
    Then it exits with 0 and stdout includes "# Hello"

  Scenario: Several skills in one dependency require a selector
    Given a fresh workspace
    And a git repo "multi" with tag "v1" holding:
      | path                      | content                                    |
      | skills/alpha/SKILL.md     | ---\ndescription: Alpha skill\n---\n# A\n  |
      | skills/beta/SKILL.md      | ---\ndescription: Beta skill\n---\n# B\n   |
    And the project has the git dependency "db" from "multi" tag "v1" subdir ""
    When I run skills with ""
    Then it exits with 0 and stdout is:
      """
      db@v1  db/alpha  Alpha skill
      db@v1  db/beta  Beta skill
      """
    When I run skills with "db"
    Then it exits with 0 and stdout is:
      """
      db@v1  db/alpha  Alpha skill
      db@v1  db/beta  Beta skill
      """
    When I run skills with "db SKILL.md"
    Then it exits with 2 and stderr includes "choose a skill"
    When I run skills with "db/beta"
    Then it exits with 0 and stdout is:
      """
      db@v1
      ---
      description: Beta skill
      ---
      # B
      """

  Scenario: A dependency with no skill is remembered and falls back to agentica doc
    Given a fresh workspace
    And a git repo "plain" with tag "v1" holding:
      | path            | content                    |
      | src/lib.agc     | def x() -> Int = 1         |
      | src/extra.agc   | def y() -> Int = 2         |
    And the project has the git dependency "plain" from "plain" tag "v1" subdir ""
    And installed deps "plain" has "src/lib.agc" and "src/extra.agc"
    When I run skills with ""
    Then it exits with 0 and stdout is:
      """
      plain@v1  (no skill)
      """
    When the git repo "plain" is removed
    And I run skills with ""
    Then it exits with 0 and stdout is:
      """
      plain@v1  (no skill)
      """
    When I run skills with "plain"
    Then it exits with 0 and stdout is:
      """
      plain@v1  (no skill)
        agentica doc deps/plain/src/extra.agc
        agentica doc deps/plain/src/lib.agc
      """

  Scenario: A link in skills is refused for both git and local dependencies
    Given a fresh workspace
    And a git repo "linked" with tag "v1" having a symlink "skills/demo/link.md" to "../../a.agc"
    And the project has the git dependency "glink" from "linked" tag "v1" subdir ""
    When I run skills with "glink"
    Then it exits with 1 and stderr includes "link"
    Given a local path dependency "llink" with a symlink in skills
    When I run skills with "llink"
    Then it exits with 1 and stderr includes "link"

  Scenario: Files outside the skill folder and unsafe paths are refused
    Given a fresh workspace
    And a local path dependency "db" with skills:
      | path                         | content                              |
      | skills/demo/SKILL.md         | ---\ndescription: Demo\n---\n# D\n   |
      | skills/demo/.hidden.md       | hidden                               |
      | skills/demo/code.agc         | # code                               |
      | skills/other/SKILL.md        | ---\ndescription: Other\n---\n# O\n  |
    Then requesting each unsafe file from "db/demo" exits with 2:
      | file                 |
      | ../other/SKILL.md    |
      | .hidden.md           |
      | /etc/passwd          |
      | a\\b.md              |
      | C:x.md               |
      | code.agc             |
      | missing.md           |

  Scenario: A lock with a hostile url, tag or commit is refused
    Given a fresh workspace
    Then each hostile lock entry for "bad" fails with exit 1 and its validation error:
      | url                                  | tag   | commit                                   | message                |
      | --upload-pack=sh                     | v1    | 0123456789abcdef0123456789abcdef01234567 | must not start with    |
      | ext::sh -c true                      | v1    | 0123456789abcdef0123456789abcdef01234567 | https:// or file://    |
      | https://example.invalid/owner/repo   | -bad  | 0123456789abcdef0123456789abcdef01234567 | safe git tag           |
      | https://example.invalid/owner/repo   | v1    | not-a-hex-commit                         | lowercase hex digits   |

  Scenario: One failing dependency does not hide another and transitive deps are omitted
    Given a fresh workspace
    And a git repo "good" with tag "v1" holding:
      | path                   | content                                   |
      | skills/g/SKILL.md      | ---\ndescription: Good guide\n---\n# G\n  |
    And the project has the git dependency "good" from "good" tag "v1" subdir ""
    And the project has a broken git dependency "broken"
    And the lock also has a transitive dependency "trans"
    When I run skills with ""
    Then it exits with 1 and stdout includes "broken@v1  (error:"
    And stdout includes "good@v1  good  Good guide"
    And stdout does not include "trans"
    When I run skills with "--json"
    Then it exits with 1 and json lists 2 packages with error on "broken" and skill on "good"

  Scenario: An unreadable SKILL.md reports its dependency error without hiding others
    Given a fresh workspace
    And a local path dependency "badutf" with invalid UTF-8 in SKILL.md
    And a local path dependency "okdep" with skills:
      | path                    | content                                 |
      | skills/ok/SKILL.md      | ---\ndescription: Works\n---\n# Ok\n    |
    When I run skills with ""
    Then it exits with 1 and stdout includes "badutf@path  (error:"
    And stdout includes "UTF-8"
    And stdout includes "okdep@path  okdep  Works"

  Scenario: Path dependency, local workspace member, workspace dependency, test group and subfolder discovery
    Given a fresh workspace
    And a workspace with member "common" and app "app"
    And a git repo "ws" with tag "ws-1" holding:
      | path                        | content                                   |
      | core/skills/c/SKILL.md      | ---\ndescription: Core skill\n---\n# C\n  |
    And a git repo "tpkg" with tag "t-1" holding:
      | path                        | content                                   |
      | skills/t/SKILL.md           | ---\ndescription: Test helper\n---\n# T\n |
    And the app depends on workspace member "common", path "local", workspace dep "ws" member "core", and test dep "tpkg"
    When I run skills from "app/src" with ""
    Then it exits with 0 and stdout is:
      """
      common@workspace  common  Common skill
      local@path  (no skill)
      tpkg@t-1  tpkg  Test helper
      ws/core@ws-1  ws/core  Core skill
      """
    When I run skills from "app" with "local"
    Then it exits with 0 and stdout includes "agentica doc ../local/a.agc"
    When I run skills from "app" with "ws/core"
    Then it exits with 0 and stdout includes "# C"
    When I edit the workspace member "common" skill to "Updated"
    And I run skills from "app" with "common"
    Then it exits with 0 and stdout includes "Updated"

  Scenario: CRLF is normalized and control characters are escaped
    Given a fresh workspace
    And a local path dependency "ctrl" with control bytes in SKILL.md
    When I run skills with "ctrl"
    Then it exits with 0 and stdout equals the escaped control text
    When I run skills with "ctrl --json"
    Then it exits with 0 and stdout is valid json with no raw control characters

  Scenario: Description forms in front matter are extracted cleanly
    Given a fresh workspace
    And a local path dependency "forms" with all description forms
    When I run skills with ""
    Then it exits with 0 and stdout is:
      """
      forms@path  forms/s0  one two
      forms@path  forms/s1  one two
      forms@path  forms/s2  one two
      forms@path  forms/s3  one two
      forms@path  forms/s4  one two
      forms@path  forms/s5  one two
      """

  Scenario: Tag fallback succeeds when commit fetch is refused and rejects a moved tag
    Given a fresh workspace
    And a git repo "tagonly" with tag "v1" where commit fetch is refused
    And the project has the git dependency "tagonly" from "tagonly" tag "v1" subdir ""
    When I run skills with "tagonly"
    Then it exits with 0 and stdout includes "# TagOnly"
    Given a git repo "moved" with moved tag "v1"
    And the project has the git dependency "moved" from "moved" tag "v1" subdir ""
    When I run skills with "moved"
    Then it exits with 1 and stderr includes "commit"

  Scenario: Help and bad usage exit codes
    Given a fresh workspace
    When I run skills with "--help"
    Then it exits with 0 and stdout includes "Usage:"
    When I run skills with "--nope"
    Then it exits with 2 and stderr includes "unknown option"
    When I run skills with "a b c"
    Then it exits with 2 and stderr includes "usage"
