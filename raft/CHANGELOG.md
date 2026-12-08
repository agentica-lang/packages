# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

- Add `raft`, a library for replicated state machines in the spirit of ra, in phases (packages#362). This first part has no member and no socket: the log of a member with the rules of section 5.3 of the Raft paper (the consistency check, the deletion of conflicting entries, repeated messages that change nothing), and the messages of Figure 2 with their `Term` bytes and the frames of an AppendEntries cut under a size. They are internal until the first release. Needs Agentica 0.42.0-beta.2.
