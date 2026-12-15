## The elections of sections 5.2 and 5.4.1: a timeout makes a candidate, a majority of votes a leader, and a term ahead
## of the node's own makes it a follower. A new leader appends an entry of its term, a no-op, so that it can commit the
## entries of the terms before it (thesis 6.4).

import Types from "../types"
import Log from "log"
import Members from "members"
import Replication from "replication"
import Rpc from "rpc"
import Versions from "versions"
import {
  Effect, Node, Progress, Role, Stepped, arm, foreign?, idle, non_voting?, own_ballots, own_votes, peers, quorum,
  relinquished, voter_peers,
} from "node"

## A new term in which the node asks for the votes of its peers, after voting for itself when it is a voter: a node
## that its own latest list leaves out asks them as well and counts only theirs (thesis 4.2.2). The members that do not
## vote are asked too, and their answers count for nothing (`heard_from?`): one whose log is ahead of the candidate's
## is `outpaced` by it, and may be the only one that can win. Only a leader has a
## progress, and `catch_up` is the only way out of leading, so there is none to clear.
def campaign(node: Node) -> Stepped
  candidate = arm(
    node.with(
      term: node.term + 1,
      voted_for: some(node.config.me),
      role: Role.Candidate(own_ballots(node)),
      ack: none,
      incoming: none,
      outpaced: false,
    ),
  )

  if own_votes(candidate) >= quorum(candidate)
    lead(candidate)
  else
    request = Rpc.RequestVote(
      term: candidate.term,
      candidate: candidate.config.me,
      last_log_index: Log.last_index(candidate.log),
      last_log_term: Log.last_term(candidate.log),
      uid: candidate.config.uid,
    )

    Stepped(
      node: candidate,
      effects: peers(candidate).map(->(peer) { Effect.Send(peer, Rpc.Message.Request(request)) }),
    )
  end
end

## Figure 2, all servers: a term ahead of ours makes us a follower in it, with no vote there yet. The timer re-arms on
## any higher term on purpose, as etcd and LogCabin do; the pre-vote of P3.3 stops a disruptive server.
def catch_up(node: Node, term: Int) -> Node
  if term > node.term
    relinquished(node.with(term: term, voted_for: none))
  else
    node
  end
end

## RequestVote receiver (Figure 2, with the election restriction of 5.4.1). A member that does not vote grants a vote
## only to a candidate whose log is ahead of its own: that log may hold the entry that makes the member a voter, whose
## vote the candidate then needs (a leader that appended the promotion of the only other member and crashed). A vote
## that a candidate does not count costs nothing: only a node that is counted by the list of the candidate matters.
## A node whose record names other data than its own (`foreign?`) grants none: it is not that member.
##
## A member that does not vote and refuses a voter because its own log is ahead of the voter's is `outpaced`: it may
## hold the log that the group needs (it was appended to it, and no voter has it yet), so it is the only one that can
## win, and it starts an election at its timeout (thesis 4.2.2: a node that its list leaves out may). It never does
## otherwise, and a leader that it hears clears it.
def vote(node: Node, candidate: String, request: Rpc.RequestVote) -> Stepped
  free = node.voted_for == none or node.voted_for == some(candidate)
  eligible = not foreign?(node) and (not non_voting?(node) or ahead?(node.log, request))
  granted = eligible and request.term == node.term and free and up_to_date?(node.log, request)
  # Granting a vote restarts the timer: the candidate may win, and we should give it time.
  voter = grant(node, candidate, granted).with(outpaced: node.outpaced or outpaces?(node, candidate, request))

  reply = Rpc.VoteReply(term: voter.term, granted: granted, uid: node.config.uid)
  Stepped(node: voter, effects: [Effect.Send(candidate, Rpc.Message.Voted(reply))])
end

## The candidate's log is more up to date than ours: the later last term wins, and with the same one the longer log
## (5.4.1).
def ahead?(log: Log.Log, request: Rpc.RequestVote) -> Bool
  later = request.last_log_term > Log.last_term(log)
  longer = request.last_log_term == Log.last_term(log) and request.last_log_index > Log.last_index(log)
  later or longer
end

def counted(node: Node, voter: String, reply: Rpc.VoteReply) -> Stepped
  case node.role
    Role.Candidate(votes) if reply.term == node.term and reply.granted and not votes.include?(voter) ->
      won = votes.push(voter)
      candidate = node.with(role: Role.Candidate(won))
      if won.size >= quorum(candidate)
        lead(candidate)
      else
        idle(candidate)
      end

    _ -> idle(node)
  end
end

private

# The leader starts with a no-op of its term (thesis 6.4): it cannot commit an entry of an earlier term by counting
# (5.4.2), and this entry of its own, once committed, commits them all. A group of one has heard every member already,
# so it may raise the version at once; a leader of more waits for their replies.
def lead(node: Node) -> Stepped
  start = Log.last_index(node.log) + 1
  progress: Map[String, Progress] = {}
  for peer in peers(node)
    progress = progress.put(peer, Progress(next_index: start, match_index: 0))
  end

  leaving = Members.leaving(node)
  for peer in leaving.keys
    gone = leaving[peer]
    progress = progress.put(
      peer,
      Progress(next_index: start, match_index: 0, leaves_at: gone.index, record: some(gone.record)),
    )
  end

  leader = node.with(role: Role.Leader, progress: progress, logged_version: Versions.logged(node.log, node.snapshot))

  noop = Replication.own_entry(
    leader,
    Replication.next_entry(leader, Types.EntryKind.Noop, Bytes.from_list([]).unwrap!),
  )

  raised = Replication.raising(noop.node)
  Stepped(node: raised.node, effects: noop.effects + raised.effects)
end

# A voter of the list of the node asks, in the term of the node, with a log behind its own.
def outpaces?(node: Node, candidate: String, request: Rpc.RequestVote) -> Bool
  (
    non_voting?(node) and
    request.term == node.term and
    voter_peers(node).include?(candidate) and
    not up_to_date?(node.log, request)
  )
end

def grant(node: Node, candidate: String, granted: Bool) -> Node
  if granted
    arm(node.with(voted_for: some(candidate)))
  else
    node
  end
end

# The candidate's log is at least as up to date as ours.
def up_to_date?(log: Log.Log, request: Rpc.RequestVote) -> Bool
  same = request.last_log_term == Log.last_term(log) and request.last_log_index == Log.last_index(log)
  same or ahead?(log, request)
end
