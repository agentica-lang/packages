---
title: raft
description: Replicated state machines with the Raft consensus algorithm, in the spirit of ra. In progress; no release yet.
category: Infrastructure
keywords: [raft, consensus, replication, state machine]
---

`raft` will run a state machine that you write on three to five members, so that a command it acknowledges is not lost while a majority of the members is alive. It is built in phases (packages#362) and has no release yet.

This part has the log of a member, with the rules of section 5.3 of the [Raft paper](https://raft.github.io/raft.pdf), the messages of its Figure 2 with their bytes, and the elections of the core (sections 5.2 and 5.4.1): who votes for whom, and when a leader is elected. Replication comes next. It has no member, no socket and no disk, and nothing in it is a stable API.

The commands of the state machine are bytes in the log: the state machine carries its own codec, as a package cannot encode a type of its user.
