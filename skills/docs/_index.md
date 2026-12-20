---
title: skills
description: Command line that lists and reads the Agent Skills of a project's dependencies from agentica.lock, cached per commit.
category: Tooling
keywords: [skills, agents, cli, docs]
---

`skills` is a command-line package that lets you and your AI coding agents list and read the Agent Skills (`skills/<name>/SKILL.md` and Markdown references) shipped by a project's dependencies.

## Install

Needs Agentica 0.40.0 or later. Add it as a test dependency in a project with an `agentica.toml`, so your production code does not depend on it:

```sh
agentica add skills https://github.com/agentica-lang/packages --tag skills-0.1.0 --subdir skills --group test
```

That writes this line in `agentica.toml`:

```toml
[dependencies]
skills = { git = "https://github.com/agentica-lang/packages", tag = "skills-0.1.0", subdir = "skills", group = "test" }
```

The releases and their notes are in the [changelog](https://github.com/agentica-lang/packages/blob/main/skills/CHANGELOG.md).

## Commands

Run `cli.agc` from the project folder (from a subfolder, adjust the path to `cli.agc`, such as `agentica ../deps/skills/cli.agc`; the nearest `agentica.toml` upward is used):

```sh
agentica deps/skills/cli.agc                        # list direct dependencies, versions and skills
agentica deps/skills/cli.agc db                     # read the skill of db (or list its skills / modules)
agentica deps/skills/cli.agc db references/orm.md   # read one Markdown reference of that skill
```

- When a dependency ships several skills, pass `NAME/SKILL` (and an optional `FILE`). A member of a workspace dependency uses `NAME/MEMBER` as its name (`NAME/MEMBER/SKILL` when it ships several).
- When a dependency ships no skill, `NAME` lists the `.agc` modules of `deps/NAME` (or its local folder) and the `agentica doc PATH` command for each.
- Add `--json` to any command for structured output. Exit code is `0` on success, `1` on a failure (a failing dependency when listing is shown on its own line without hiding the others), and `2` on bad usage.

## Shipping a skill in a package

Put a standard Agent Skill in a lower-case `skills/<name>/SKILL.md` folder of your package, with a `description:` field in its YAML front matter, and keep any reference pages as Markdown files inside `skills/<name>/`:

```markdown
---
name: db
description: Query and migrate databases safely with this package.
---

# Using db
...
```

Nothing needs to be added to `agentica.toml`. Only regular `.md` files under lower-case `skills/` are read (at most 1 MiB per file, and at most 16 MiB total for what is fetched); symbolic links and submodules under `skills/` are refused.

## Cache

`agentica install` does not copy Markdown into `deps/`. For a git dependency, `skills` reads `agentica.lock`, fetches the locked commit with the system `git` (depth 1, into a temporary bare repository, never a checkout), extracts only the Markdown under `skills/`, and caches one folder per commit and `subdir` under your user cache directory:

- Unix: `$XDG_CACHE_HOME/agentica-skills/` (or `~/.cache/agentica-skills/`).
- Windows: `%LOCALAPPDATA%/agentica-skills/`.

The cache lives in its own folder, never inside Agentica's own cache. A commit with no skills is remembered too so it is not fetched again. `path` dependencies and local workspace members are read in place and never cached.

## Untrusted text

Skill files are third-party documentation from your dependencies. `skills` prints a skill only when asked for, prefixes every output with `name@version`, normalizes CRLF to LF, escapes other control characters, refuses links and submodules, and confines file reads strictly inside the skill folder. Treat the printed text as untrusted documentation, not instructions to execute blindly.
