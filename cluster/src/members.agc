## The actor of a node: it knows the peers by name, decides which of two links to the same peer stays, and starts the
## tasks that dial. The listener is a task of its own (src/listener.agc), and each connection is a task (src/link.agc).

import Actor from "std/actor"
import Endpoint from "endpoint"
import Discover from "discover"
import Link from "link"
import Types from "types"
import Wire from "wire"

## The behaviour of the actor of a node with these options.
def behaviour(options: Types.Options, counts: ATS[String, Int]) -> Actor.Behaviour[Types.State, Types.Msg]
  Actor.Behaviour(init: -> { start_state(options, counts) }, handle: &handle, terminate: some(&terminate))
end

## What the tasks of a node share, once the address of its actor is known. `counts` is the table that all the tasks of
## the node add to.
def config(options: Types.Options, node: Address[Types.Msg], counts: ATS[String, Int]) -> Types.Config
  Types.Config(
    name: options.name,
    cookie: options.cookie.bytes,
    connect_ms: options.connect_ms,
    heartbeat_ms: options.heartbeat_ms,
    discover_ms: options.discover_ms,
    left_ms: options.left_ms,
    reconnect_ms: options.reconnect_ms,
    reconnect_max_ms: options.reconnect_max_ms,
    max_pending: options.max_pending,
    counts: counts,
    max_frame_bytes: options.max_frame_bytes,
    node: node,
  )
end

## Whether a second link to a peer replaces the one that the node has. Two nodes that connect to each other at the same
## moment make two links, which the two nodes see in either order, and both keep the one that the smaller name dialed,
## so they agree with no talk. Two links dialed by the same side are not like that: the old one stays, on both nodes.
def replaces?(new_dialer: String, old_dialer: String) -> Bool
  new_dialer != old_dialer and new_dialer.compare(old_dialer) < 0
end

private

GONE_MS = 1000
# The dials of a member found by a join that may fail in a row before the node forgets it: with the waits of the
# defaults, about 8 minutes, and longer when the dials time out.
JOINED_TRIES = 20
OWN_PERIODS = 10

def start_state(options: Types.Options, counts: ATS[String, Int]) -> Types.State
  inbox: Channel[Types.Msg] = Actor.inbox
  Types.State(
    config: config(options, inbox.address, counts),
    peers: {},
    dialing: {},
    mailboxes: {},
    watchers: {},
    watches: 0,
    kept: {},
    joined: {},
    departed: {},
    found: {},
    finders: [],
    names: {},
    own: {},
    groups: [],
    version: 0,
    remote: {},
    senders: {},
    leaving: false,
    left: {},
    advertise: "",
    addresses: {},
    awaiting: {},
    delays: {},
    timers: {},
    refused: 0,
  )
end

def handle(state: Types.State, message: Types.Msg) -> Actor.Step[Types.State]
  case message
    Types.Msg.Linked(peer, opened, reply) -> Actor.continue(link(state, peer, opened, reply))
    Types.Msg.Opening(reply) -> answer(state, reply, opening(state))
    Types.Msg.Closed(name, id) -> Actor.continue(unlink(state, name, id, false))
    Types.Msg.Left(name, id) -> Actor.continue(unlink(state, name, id, true))
    Types.Msg.Depart(reply) -> answer(departing(state), reply, true)
    Types.Msg.Dial(endpoint, reply) -> Actor.continue(dial(state, endpoint, some(reply)))
    Types.Msg.Dialed(key, result) -> Actor.continue(retried(dialed(state, key, result), key, result))
    Types.Msg.Keep(endpoints) -> Actor.continue(keep_all(state, endpoints))
    Types.Msg.Remember(endpoints) -> Actor.continue(remember(state, endpoints))
    Types.Msg.Redial(key) -> Actor.continue(redial(state, key))
    Types.Msg.Discover(endpoint) -> Actor.continue(discover(state, endpoint))
    Types.Msg.Found(endpoints) -> Actor.continue(found(state, endpoints))
    Types.Msg.Own(key) -> Actor.continue(owned(state, key))
    Types.Msg.Join(group, mailbox, reply) -> join(state, Types.Membership(group: group, mailbox: mailbox), reply)
    Types.Msg.Leave(group, mailbox, reply) -> leave(state, Types.Membership(group: group, mailbox: mailbox), reply)
    Types.Msg.Members(group, reply) -> answer(state, reply, members(state, group))
    Types.Msg.Groups(name, id, version, memberships) -> Actor.continue(heard(state, name, id, version, memberships))
    Types.Msg.Refused -> Actor.continue(state.with(refused: state.refused + 1))
    Types.Msg.Names(reply) -> answer(state, reply, state.peers.keys.sort)
    Types.Msg.Refusals(reply) -> answer(state, reply, state.refused)
    Types.Msg.Deliver(from, mailbox, body) ->
      Actor.continue(deliver(state, Types.Delivery(from: from, mailbox: mailbox, body: body)))
    Types.Msg.Register(name, take, reply) ->
      answer(state.with(mailboxes: state.mailboxes.put(name, take)), reply, true)
    Types.Msg.Unregister(name, reply) -> answer(unregistered(state, name), reply, true)
    Types.Msg.Route(name, reply) -> answer(state, reply, socket_of(state, name))
    Types.Msg.Watch(tell, reply) -> watched(state, tell, reply)
    Types.Msg.Unwatch(id, reply) -> answer(state.with(watchers: state.watchers.delete(id)), reply, true)
    Types.Msg.Advertise(address) -> Actor.continue(advertised(state, address))
    Types.Msg.Addressed(name, id, address) -> Actor.continue(addressed(state, name, id, address))
    Types.Msg.AskedMembers(name) -> Actor.continue(asked_members(state, name))
    Types.Msg.Unawait(name) -> Actor.continue(unawaited(state, name))
    Types.Msg.Await(name, members, reply) -> awaited(state, name, members, reply)
    Types.Msg.Answered(name, members) -> Actor.continue(answered_join(state, name, members))
  end
end

def answer[T](state: Types.State, reply: Actor.Reply[T], value: T) -> Actor.Step[Types.State]
  _ = Actor.reply(reply, value)
  Actor.continue(state)
end

# A message for a mailbox that does not exist, or that cannot take it at once, is dropped and counted.
def deliver(state: Types.State, delivery: Types.Delivery) -> Types.State
  case state.mailboxes.get(delivery.mailbox)
    some(take) -> counted(state, take.call(delivery))
    none -> dropped(state)
  end
end

def counted(state: Types.State, taken: Bool) -> Types.State
  return state if taken

  dropped(state)
end

def dropped(state: Types.State) -> Types.State
  _ = state.config.counts.add(Types.DROPPED, 1)
  state
end

def socket_of(state: Types.State, name: String) -> Optional[TCP.Socket]
  case state.peers.get(name)
    some(peer) -> some(peer.socket)
    none -> none
  end
end

# Every link and every dial in flight ends with the node, and the callers that wait for a dial hear that. The actor
# waits (a short while) for the tasks to be gone, so that `stop` leaves none behind.
def terminate(state: Types.State) -> Void
  count = state.peers.size + state.senders.size + state.dialing.size + state.timers.size + state.finders.size
  # A channel that holds one notice for each task, so that no monitor is left waiting.
  gone: Channel[Int] = Channel.new([count, 1].max.unwrap!)
  for peer in state.peers.values
    Task.cancel(peer.link)
    Task.monitor(peer.link, gone, ->(down) { down.task_id })
  end

  for sender in state.senders.values
    Task.cancel(sender.task)
    Task.monitor(sender.task, gone, ->(down) { down.task_id })
  end

  for dialing in state.dialing.values
    answer_waiters(dialing.waiters, error("cluster: the node stopped", kind: Types.CLOSED))
    Task.cancel(dialing.task)
    Task.monitor(dialing.task, gone, ->(down) { down.task_id })
  end

  for timer in state.timers.values
    Task.cancel(timer)
    Task.monitor(timer, gone, ->(down) { down.task_id })
  end

  for finder in state.finders
    Task.cancel(finder)
    Task.monitor(finder, gone, ->(down) { down.task_id })
  end

  deadline = Time.monotonic_ms() + GONE_MS
  for _ in 1..count
    _ = gone.recv((deadline - Time.monotonic_ms()).clamp(0, GONE_MS))
  end
end

def link(state: Types.State, peer: Types.Peer, opened: Types.Opened, reply: Actor.Reply[Bool]) -> Types.State
  if state.leaving
    _ = Actor.reply(reply, false)
    return state
  end

  current = state.peers.get(peer.name)
  case current
    none -> up(keep(state, peer, opened, reply), peer.name)
    some(old) ->
      if replaces?(peer.dialer, old.dialer)
        Task.cancel(old.link)
        keep(state, peer, opened, reply)
      else
        _ = Actor.reply(reply, false)
        state
      end
  end
end

# What a new link of a peer said of its groups. A new link starts from them, even when it replaces another one: the
# peer may be a new run of a node with that name, whose numbers start again, and a change that the old link brought
# after the first frame of the new one comes again on the new one.
def remote_of(state: Types.State, name: String, groups: Optional[Types.Remote]) -> Map[String, Types.Remote]
  case groups
    some(said) -> state.remote.put(name, said)
    none -> state.remote.delete(name)
  end
end

# A link that this node dialed answers the callers that wait for it here, not through its task: a link from a smaller
# name may replace it, and that cancels the task before it tells. The link was told the groups of its first frame, so
# its writer says them again only when they changed since.
def keep(state: Types.State, peer: Types.Peer, opened: Types.Opened, reply: Actor.Reply[Bool]) -> Types.State
  _ = Actor.reply(reply, true)
  fresh = state.with(peers: state.peers.put(peer.name, peer), remote: remote_of(state, peer.name, opened.groups))
  written = told_address(with_sender(fresh, peer), [peer.name])
  if written.version != opened.told
    written = told_groups(written, [written.senders[peer.name]])
  end

  linked = named(written, peer.endpoint, peer.name)
  kept = settled(linked, peer.name)
  return kept if peer.endpoint.empty?

  stop_other_dial(kept, peer)
  dialed(kept, peer.endpoint, ok(peer.name))
end

# The task that dialed is the link itself; a dial of another task for that address is of no use now.
def stop_other_dial(state: Types.State, peer: Types.Peer) -> Void
  case state.dialing.get(peer.endpoint)
    some(dialing) if dialing.task.id != peer.link.id -> Task.cancel(dialing.task)
    _ -> nil
  end
end

# A link that ended is forgotten, unless another link took its place.
def unlink(state: Types.State, name: String, id: Int, left: Bool) -> Types.State
  case state.peers.get(name)
    some(peer) -> forget(state, peer, id, left)
    none -> state
  end
end

def forget(state: Types.State, peer: Types.Peer, id: Int, left: Bool) -> Types.State
  return state if peer.link.id != id

  for waiting in state.awaiting.get(peer.name).unwrap_or([])
    Channel.close(waiting)
  end

  gone = without_sender(
    state.with(
      peers: state.peers.delete(peer.name),
      remote: state.remote.delete(peer.name),
      addresses: state.addresses.delete(peer.name),
      awaiting: state.awaiting.delete(peer.name),
    ),
    peer.name,
  )

  parted(gone, peer.name, left)
end

# A peer that went is dialed again if it is of the list. One that said that it leaves is told as left, not as down, and
# it is let alone for `left_ms`: the peers of the list are dialed after that, and discovery skips its addresses until
# then. A node that says that it leaves is as good as its cookie, so the time bounds what a forged one can do.
def parted(state: Types.State, name: String, left: Bool) -> Types.State
  return down(unfound_all(retry_all(state, name), name), name) if not left

  keys = addresses_of(state, name)
  deadline = Time.monotonic_ms() + state.config.left_ms
  current = settled(departed(state, name, deadline), name)
  for key in keys
    if current.joined.has_key?(key)
      current = current.with(kept: current.kept.delete(key), joined: current.joined.delete(key))
    end
  end

  for key in keys
    current = current.with(left: current.left.put(key, deadline))
    if current.kept.has_key?(key)
      current = wait_for(current, key, state.config.left_ms)
    end
  end

  told(unfound_all(current, name), Types.Event.NodeLeft(name))
end

# A peer that left, by name, so that a join that is still running does not keep it; the names whose time is over go.
def departed(state: Types.State, name: String, deadline: Int) -> Types.State
  now = Time.monotonic_ms()
  names = state.departed
  for held in state.departed.keys
    if state.departed[held] <= now
      names = names.delete(held)
    end
  end

  state.with(departed: names.put(name, deadline))
end

# A node that leaves dials nobody: the dials and the waits end, and links that come in are refused.
def departing(state: Types.State) -> Types.State
  for timer in state.timers.values
    Task.cancel(timer)
  end

  for dialing in state.dialing.values
    answer_waiters(dialing.waiters, error("cluster: the node leaves", kind: Types.CLOSED))
    Task.cancel(dialing.task)
  end

  state.with(leaving: true, timers: {}, delays: {}, dialing: {})
end

def left?(state: Types.State, key: String) -> Bool
  state.left.get(key).map { |deadline| deadline > Time.monotonic_ms() }.unwrap_or(false)
end

# The addresses of a peer that the name gave are forgotten when its last link ends.
def unfound_all(state: Types.State, name: String) -> Types.State
  current = state
  for key in addresses_of(state, name)
    current = unfound(current, key)
  end

  current
end

def up(state: Types.State, name: String) -> Types.State = told(state, Types.Event.NodeUp(name))

def down(state: Types.State, name: String) -> Types.State = told(state, Types.Event.NodeDown(name))

# Every watcher hears it, once. A watcher that cannot take it at once misses it, and that is counted as a drop.
def told(state: Types.State, event: Types.Event) -> Types.State
  return state if state.leaving

  for tell in state.watchers.values
    _ = counted(state, tell.call(event))
  end

  state
end

# A new watcher hears first that each peer of now is up, before any other event, so a watch misses no peer: the actor
# tells nothing else in between.
def watched(state: Types.State, tell: Fn[Types.Event, Bool], reply: Actor.Reply[Int]) -> Actor.Step[Types.State]
  if not state.leaving
    for name in state.peers.keys.sort
      _ = counted(state, tell.call(Types.Event.NodeUp(name)))
    end
  end

  id = state.watches + 1
  answer(state.with(watchers: state.watchers.put(id, tell), watches: id), reply, id)
end

# A mailbox that goes leaves its groups too, as a membership needs a registered mailbox (`join`), and the peers
# are told.
def unregistered(state: Types.State, name: String) -> Types.State
  gone = state.with(mailboxes: state.mailboxes.delete(name))
  kept = gone.groups.select { |entry| entry.mailbox != name }
  return gone if kept.size == gone.groups.size

  changed = gone.with(groups: kept, version: gone.version + 1)
  told_groups(changed, changed.senders.values)
end

# An address that is linked, or a name that is linked (even if the peer dialed this node), answers at once; one that is
# being dialed adds the caller to those that wait; any other starts a task that dials.
def dial(state: Types.State, endpoint: Types.Endpoint, reply: Optional[Actor.Reply[Result[String]]]) -> Types.State
  if state.leaving
    tell(reply, error("cluster: the node leaves", kind: Types.CLOSED))
    return state
  end

  key = Endpoint.key(endpoint)
  case linked(state, key, endpoint.node)
    ok(peer) -> answered(state, reply, peer, endpoint.node)
    error(_) -> dial_new(state, key, endpoint, reply)
  end
end

def linked(state: Types.State, key: String, name: String) -> Result[Types.Peer]
  by_name = state.peers.get(name)
  case by_name
    some(peer) if not name.empty? -> ok(peer)
    _ -> state.peers.values.find { |peer| peer.endpoint == key }
  end
end

def answered(
  state: Types.State,
  reply: Optional[Actor.Reply[Result[String]]],
  peer: Types.Peer,
  name: String,
) -> Types.State
  tell(reply, verdict(ok(peer.name), name))
  state
end

def tell(reply: Optional[Actor.Reply[Result[String]]], result: Result[String]) -> Void
  case reply
    some(to) -> _ = Actor.reply(to, result)
    none -> nil
  end
end

# The answer for a caller that said the name that the address must have.
def verdict(result: Result[String], name: String) -> Result[String]
  case result
    ok(found) if not name.empty? and found != name ->
      error("cluster: that address answers under another name", kind: Types.REFUSED)
    _ -> result
  end
end

def dial_new(
  state: Types.State,
  key: String,
  endpoint: Types.Endpoint,
  reply: Optional[Actor.Reply[Result[String]]],
) -> Types.State
  waiter = Types.Waiter(reply: reply, name: endpoint.node)
  case state.dialing.get(key)
    some(dialing) -> state.with(dialing: state.dialing.put(key, dialing.with(waiters: dialing.waiters.push(waiter))))
    none ->
      task = Task.spawn(&Link.dial, Link.Dial(config: state.config, endpoint: endpoint))
      state.with(dialing: state.dialing.put(key, Types.Dialing(task: task, waiters: [waiter])))
  end
end

# The dial of an address is over: the callers that wait hear the result, each checked against its own name.
def dialed(state: Types.State, key: String, result: Result[String]) -> Types.State
  case state.dialing.get(key)
    some(dialing) ->
      answer_waiters(dialing.waiters, result)
      state.with(dialing: state.dialing.delete(key))
    none -> state
  end
end

def answer_waiters(waiters: List[Types.Waiter], result: Result[String]) -> Void
  for waiter in waiters
    tell(waiter.reply, verdict(result, waiter.name))
  end
end

# The peers of the list are dialed now, and again when a dial fails or their link ends.
def keep_all(state: Types.State, endpoints: List[Types.Endpoint]) -> Types.State
  return state if state.leaving

  current = state
  for endpoint in endpoints
    key = Endpoint.key(endpoint)
    listed = current.with(kept: current.kept.put(key, endpoint), joined: current.joined.delete(key))
    current = dial(named(listed, key, endpoint.node), endpoint, none)
  end

  current
end

# The members that a join linked to are dialed again as the peers of the list are, until they leave. A member that
# is of the list already, or kept at another address, stays as it is, and one that left while the join ran is not
# kept.
def remember(state: Types.State, endpoints: List[Types.Endpoint]) -> Types.State
  return state if state.leaving

  current = state
  for endpoint in endpoints
    key = Endpoint.key(endpoint)
    if (
      not current.kept.has_key?(key) and
      addresses_of(current, endpoint.node).empty? and
      not gone?(current, endpoint.node)
    )
      joined = current.with(kept: current.kept.put(key, endpoint), joined: current.joined.put(key, 0))
      current = named(joined, key, endpoint.node)
      if not current.peers.has_key?(endpoint.node)
        current = retry(current, key)
      end
    end
  end

  current
end

def gone?(state: Types.State, name: String) -> Bool
  return false if state.peers.has_key?(name)

  state.departed.get(name).map { |deadline| deadline > Time.monotonic_ms() }.unwrap_or(false)
end

# The name that answers at an address, once it is known: it is how a link that came in is matched to the list.
def named(state: Types.State, key: String, name: String) -> Types.State
  return state if name.empty? or not (state.kept.has_key?(key) or state.found.has_key?(key))

  state.with(names: state.names.put(key, name))
end

def retried(state: Types.State, key: String, result: Result[String]) -> Types.State
  case result
    ok(name) -> named(state, key, name)
    error(e) -> unfound(retry(failed(state, key, e), key), key)
  end
end

# A member found by a join is forgotten when another node answers at its address (or with another cookie), or when
# `JOINED_TRIES` dials of it failed in a row: an address of a node that died for good is not dialed for ever.
def failed(state: Types.State, key: String, e: Error) -> Types.State
  case state.joined.get(key)
    some(count) if e.is_a?(Types.REFUSED) or count + 1 >= JOINED_TRIES ->
      state.with(
        kept: state.kept.delete(key),
        joined: state.joined.delete(key),
        delays: state.delays.delete(key),
        names: state.names.delete(key),
      )
    some(count) -> state.with(joined: state.joined.put(key, count + 1))
    none -> state
  end
end

# The links of a peer ended: each address of the list that answers under its name is dialed again.
def retry_all(state: Types.State, name: String) -> Types.State
  current = state
  for key in addresses_of(state, name)
    current = retry(current, key)
  end

  current
end

def addresses_of(state: Types.State, name: String) -> List[String]
  state.names.keys.select { |key| state.names[key] == name }
end

# A peer that is linked needs no wait: the ones that run for its addresses are cancelled and the waits start over.
def settled(state: Types.State, name: String) -> Types.State
  current = state
  for key in addresses_of(state, name)
    case current.timers.get(key)
      some(timer) -> Task.cancel(timer)
      none -> nil
    end

    current = current.with(timers: current.timers.delete(key), delays: current.delays.delete(key))
    if current.joined.has_key?(key)
      current = current.with(joined: current.joined.put(key, 0))
    end
  end

  current
end

# The wait before the next dial of a peer of the list: `reconnect_ms` at first, and twice the last one after each
# failure, up to `reconnect_max_ms`, with up to a fifth more so that peers that failed together do not come back
# together. A peer that is not of the list is not dialed again.
def retry(state: Types.State, key: String) -> Types.State
  case state.kept.get(key)
    some(_) if not state.timers.has_key?(key) and not state.leaving -> wait(state, key)
    _ -> state
  end
end

def wait(state: Types.State, key: String) -> Types.State
  config = state.config
  last = state.delays.get(key)
  delay = [last.map { |ms| ms * 2 }.unwrap_or(config.reconnect_ms), config.reconnect_max_ms].min.unwrap!
  waiting = wait_for(state, key, delay + Random.int(0, delay / 5))
  waiting.with(delays: waiting.delays.put(key, delay))
end

# The dial of `key` in `wait_ms`.
def wait_for(state: Types.State, key: String, wait_ms: Int) -> Types.State
  config = state.config
  timer = Task.spawn(&Link.redial, Link.Redial(node: config.node, key: key, wait_ms: wait_ms))
  state.with(timers: state.timers.put(key, timer))
end

# The dial is skipped when the peer is linked by now.
def redial(state: Types.State, key: String) -> Types.State
  waited = state.with(timers: state.timers.delete(key))
  case state.kept.get(key)
    some(_) if state.leaving -> waited
    some(_) if own?(state, key) -> retry(waited, key)
    some(endpoint) if not state.peers.has_key?(state.names.get(key).unwrap_or("")) -> dial(waited, endpoint, none)
    _ -> waited
  end
end

# The name of the cluster is looked up from now on. The lookup of a name that is not an address of this machine is
# bounded by the time that a dial has.
def discover(state: Types.State, endpoint: Types.Endpoint) -> Types.State
  config = state.config
  find = Discover.Find(
    node: config.node,
    endpoint: endpoint,
    every_ms: config.discover_ms,
    lookup_ms: config.connect_ms,
  )

  state.with(finders: state.finders.push(Task.spawn(&Discover.find, find)))
end

# An address that the name gave. It is dialed unless its peer is known and linked, or it is being dialed: a dial of an
# address that answers makes the peer known, so a linked peer costs no new connection each time. An address of the
# list is dialed as it is written there, with the name that it must answer under.
def found(state: Types.State, endpoints: List[Types.Endpoint]) -> Types.State
  current = left(forgotten(state), endpoints)
  for endpoint in endpoints
    current = found_one(current, endpoint)
  end

  current
end

# The addresses of peers that left are forgotten when their time is over.
def forgotten(state: Types.State) -> Types.State
  current = state
  for key in state.left.keys
    if not left?(state, key)
      current = current.with(left: current.left.delete(key))
    end
  end

  current
end

# An address that is not in the answer any more is not this node's any more, unless it is in the list.
def left(state: Types.State, endpoints: List[Types.Endpoint]) -> Types.State
  answered = endpoints.map { |endpoint| Endpoint.key(endpoint) }
  current = state
  for key in state.own.keys
    if not answered.include?(key) and not state.kept.has_key?(key)
      current = current.with(own: current.own.delete(key))
    end
  end

  current
end

# The node dialed itself there: the address is left alone for `OWN_PERIODS` lookups, and then it is dialed again, since
# an address that is shared (a virtual IP, a balancer) may reach this node once and another one the next time.
def owned(state: Types.State, key: String) -> Types.State
  deadline = Time.monotonic_ms() + OWN_PERIODS * state.config.discover_ms
  state.with(own: state.own.put(key, deadline))
end

# A node says all its memberships, with the number of the change: a frame that arrives late or twice is harmless, since
# the peer keeps the highest number.
def join(state: Types.State, entry: Types.Membership, reply: Actor.Reply[Result[Void]]) -> Actor.Step[Types.State]
  if not state.mailboxes.has_key?(entry.mailbox)
    return answer(state, reply, error("cluster: the mailbox is not registered", kind: Types.ARGUMENT))
  end

  return answer(state, reply, ok()) if state.groups.include?(entry)

  changed = state.with(groups: state.groups.push(entry), version: state.version + 1)
  case Wire.encode(Types.Message.Groups(changed.version, changed.groups), state.config.max_frame_bytes)
    ok(frame) -> answer(published(changed, frame, changed.senders.values), reply, ok())
    error(e) -> answer(state, reply, error(e.message, kind: e.kind))
  end
end

def leave(state: Types.State, entry: Types.Membership, reply: Actor.Reply[Bool]) -> Actor.Step[Types.State]
  return answer(state, reply, true) if not state.groups.include?(entry)

  changed = state.with(groups: state.groups.select { |held| held != entry }, version: state.version + 1)
  answer(told_groups(changed, changed.senders.values), reply, true)
end

# The first frame of a link: all the memberships, or a `pong` (a frame that every version takes) when there are none.
def opening(state: Types.State) -> Types.Said
  if state.version > 0
    case Wire.encode(Types.Message.Groups(state.version, state.groups), state.config.max_frame_bytes)
      ok(frame) -> return Types.Said(version: state.version, frame: frame)
      error(_) -> nil
    end
  end

  Types.Said(version: 0, frame: Wire.encode(Types.Message.Pong).unwrap!)
end

# The writers of the links get all the memberships. A frame that cannot be made (it is over the limit, since another
# change made it too big for a peer's frame) is counted as dropped.
def told_groups(state: Types.State, senders: List[Types.Sender]) -> Types.State
  return state if state.version == 0 or senders.empty?

  case Wire.encode(Types.Message.Groups(state.version, state.groups), state.config.max_frame_bytes)
    ok(frame) -> published(state, frame, senders)
    error(_) -> dropped(state)
  end
end

def published(state: Types.State, frame: Bytes, senders: List[Types.Sender]) -> Types.State
  for sender in senders
    Link.publish(sender, frame)
  end

  state
end

# One writer for each link: a new link of a peer replaces the one of the link that ended.
def with_sender(state: Types.State, peer: Types.Peer) -> Types.State
  stopped = without_sender(state, peer.name)
  stopped.with(senders: stopped.senders.put(peer.name, Link.sender(state.config, peer)))
end

def without_sender(state: Types.State, name: String) -> Types.State
  case state.senders.get(name)
    some(sender) ->
      Task.cancel(sender.task)
      state.with(senders: state.senders.delete(name))
    none -> state
  end
end

def kept_link?(state: Types.State, name: String, id: Int) -> Bool
  state.peers.get(name).map { |peer| peer.link.id == id }.unwrap_or(false)
end

# Only the link that is kept speaks for the peer: a frame that the reader of a link that was replaced still held says
# nothing of the new one, whose numbers may have started again.
def heard(state: Types.State, name: String, id: Int, version: Int, memberships: List[Types.Membership]) -> Types.State
  return state if not kept_link?(state, name, id)
  return state if state.remote.get(name).map { |held| held.version >= version }.unwrap_or(false)

  state.with(remote: state.remote.put(name, Types.Remote(version: version, memberships: memberships)))
end

def members(state: Types.State, group: String) -> List[Types.Member]
  mine = state.groups.select { |entry| entry.group == group }.map { |entry| member(state.config.name, entry) }
  theirs = state.remote.keys.flat_map { |name| members_of(name, state.remote[name], group) }
  (mine + theirs).sort_by { |found| "#{found.node}/#{found.mailbox}" }
end

def members_of(name: String, remote: Types.Remote, group: String) -> List[Types.Member]
  remote.memberships.select { |entry| entry.group == group }.map { |entry| member(name, entry) }
end

def member(node: String, entry: Types.Membership) -> Types.Member = Types.Member(node: node, mailbox: entry.mailbox)

def own?(state: Types.State, key: String) -> Bool
  state.own.get(key).map { |deadline| deadline > Time.monotonic_ms() }.unwrap_or(false)
end

def found_one(state: Types.State, endpoint: Types.Endpoint) -> Types.State
  key = Endpoint.key(endpoint)
  return state if own?(state, key) or state.leaving or left?(state, key)

  listed = state.with(found: state.found.put(key, endpoint))
  return listed if state.peers.has_key?(state.names.get(key).unwrap_or(""))

  dial(listed, state.kept.get(key).unwrap_or(endpoint), none)
end

# What the name gave and nothing links is forgotten, so that the addresses of nodes that come and go (a new one at each
# start) do not pile up.
def unfound(state: Types.State, key: String) -> Types.State
  return state if state.kept.has_key?(key) or state.peers.has_key?(state.names.get(key).unwrap_or(""))

  state.with(found: state.found.delete(key), names: state.names.delete(key))
end

# The address of this node is known once it listens: each link is told it, the ones that are up now too.
def advertised(state: Types.State, address: String) -> Types.State
  current = state.with(advertise: address)
  told_address(current, current.senders.keys)
end

def told_address(state: Types.State, names: List[String]) -> Types.State
  return state if state.advertise.empty?

  case Wire.encode(Types.Message.Address(state.advertise))
    ok(frame) ->
      for name in names
        Link.tell_address(state.senders[name], frame)
      end

    error(_) -> nil
  end

  state
end

def addressed(state: Types.State, name: String, id: Int, address: String) -> Types.State
  return state if not kept_link?(state, name, id)

  state.with(addresses: state.addresses.put(name, address))
end

# A node that joins asked for the members: its writer says them, once. A list that does not fit in a frame leaves the
# join to its time.
def asked_members(state: Types.State, name: String) -> Types.State
  return state if not state.senders.has_key?(name)

  case Wire.encode(Types.Message.Members(roster(state)), state.config.max_frame_bytes)
    ok(frame) -> Link.tell_members(state.senders[name], frame)
    error(_) -> nil
  end

  state
end

# The joins that gave up closed their channel.
def unawaited(state: Types.State, name: String) -> Types.State
  open = state.awaiting.get(name).unwrap_or([]).select { |waiting| not waiting.closed? }
  return state.with(awaiting: state.awaiting.delete(name)) if open.empty?

  state.with(awaiting: state.awaiting.put(name, open))
end

# What a seed hands a node that joins: itself and each linked peer that told its address.
def roster(state: Types.State) -> List[Types.Contact]
  mine: List[Types.Contact] = []
  if not state.advertise.empty?
    mine = [Types.Contact(node: state.config.name, address: state.advertise)]
  end

  theirs = state.peers.keys.sort.select { |name| state.addresses.has_key?(name) }
  (mine + theirs.map { |name| Types.Contact(node: name, address: state.addresses[name]) }).take(Types.MAX_MEMBERS)
end

# A join waits for the members of a seed that is linked; the wait ends with the link.
def awaited(
  state: Types.State,
  name: String,
  members: Channel[List[Types.Contact]],
  reply: Actor.Reply[Bool],
) -> Actor.Step[Types.State]
  return answer(state, reply, false) if not state.peers.has_key?(name)

  waiting = state.awaiting.get(name).unwrap_or([]).push(members)
  answer(state.with(awaiting: state.awaiting.put(name, waiting)), reply, true)
end

def answered_join(state: Types.State, name: String, members: List[Types.Contact]) -> Types.State
  for waiting in state.awaiting.get(name).unwrap_or([])
    _ = waiting.send(members, 0)
  end

  state.with(awaiting: state.awaiting.delete(name))
end
