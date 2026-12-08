---
title: raft
description: Replicated state machines with the Raft consensus algorithm, in the spirit of ra. In progress; no release yet.
category: Infrastructure
keywords: [raft, consensus, replication, state machine]
---

`raft` will run a state machine that you write on three to five members, so that a command it acknowledges is not lost while a majority of the members is alive. It is built in phases (packages#362) and has no release yet.

This part has the log of a member, with the rules of section 5.3 of the [Raft paper](https://raft.github.io/raft.pdf), the messages of its Figure 2 with their bytes, the elections of the core (sections 5.2 and 5.4.1), and the replication: a leader that appends an entry of its term when it is elected, sends each follower what it lacks, and commits an entry of its term once a majority has it on disk (section 5.4.2). A follower answers an AppendEntries only when what it vouches for is on its disk, and a leader writes to its own disk while it sends. A leader that finds a follower whose log differs goes back one entry for each reply; sending the term of the conflict, as etcd does, would skip a whole term at once, and waits for a user with long divergent logs. The core is tested with a simulator that loses, repeats, delays and cuts messages and crashes nodes, and that checks the safety rules of the paper after every step; the member and the transport come next. It has no member, no socket and no disk, and nothing in it is a stable API.

The commands of the state machine are bytes in the log: the state machine carries its own codec, as a package cannot encode a type of its user.
