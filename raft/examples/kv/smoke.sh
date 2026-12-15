#!/usr/bin/env bash
# The smoke test of the group on real nodes: the replicated KV of kv.agc, three containers on a compose network, and
# curl from the host. It brings the stack up, writes and reads through every replica, pauses the leader, cuts a
# follower off the network, deletes a key, kills a follower and starts it again after enough writes for it to need a
# snapshot, kills the leader while writes go on, kills all three nodes and starts them again, and removes the stack,
# whatever the way it ends (a failure, Ctrl-C). The log is on disk, in a volume, so a node that comes back has its vote
# and its log, and every write that was acknowledged is read through every node at the end of each step.
#
# What it does not do: add or remove a node (`--scale`), which waits for the membership changes of P3 of packages#362.
#
# Needs bash 4.4 or later (empty associative arrays under `set -u`), docker with compose, curl and jq. Every wait
# polls up to a deadline; the log of the nodes is printed on failure.
# From anywhere: raft/examples/kv/smoke.sh (or `make -C raft smoke`).
set -euo pipefail

if [ "${BASH_VERSINFO[0]}" -lt 4 ] || { [ "${BASH_VERSINFO[0]}" -eq 4 ] && [ "${BASH_VERSINFO[1]}" -lt 4 ]; }; then
  echo "smoke: bash 4.4 or later is needed (this is $BASH_VERSION)" >&2
  exit 2
fi

cd "$(dirname "$0")/../.."
PROJECT=raft-kv-smoke-$$
COMPOSE=(docker compose -p "$PROJECT" -f examples/kv/docker-compose.yml)
NETWORK=${PROJECT}_default
HTTP_PORT=8080
GROUP_SECONDS=${SMOKE_GROUP_SECONDS:-30}
CALL_SECONDS=${SMOKE_CALL_SECONDS:-20}
# So small that a node that is down for a few dozen writes finds the log that it needs already replaced by a snapshot.
export SNAPSHOT_EVERY=${SMOKE_SNAPSHOT_EVERY:-10}
BULK_WRITES=${SMOKE_BULK_WRITES:-60}

declare -A IP_OF CONTAINER_OF ACKED DELETED
NODES=()
LEADER=
PAUSED=
CUT=
BIG=$(mktemp)
BACKGROUND=$(mktemp -d)
START_ERROR=$BACKGROUND/start_error
WRITER_PID=
started=$SECONDS
step_started=$SECONDS

fail() {
  echo "smoke: $*" >&2
  exit 1
}

step() {
  echo "== $* (${SECONDS}s since the start)"
  step_started=$SECONDS
}

took() {
  echo "   took $((SECONDS - step_started))s"
}

cleanup() {
  local code=$?
  trap - EXIT
  if [ "$code" -ne 0 ]; then
    if [ -s "$START_ERROR" ]; then echo "smoke: the last docker start said: $(<"$START_ERROR")" >&2; fi
    "${COMPOSE[@]}" logs --no-color --tail 40 >&2 || true
  fi
  if [ -n "$PAUSED" ]; then docker unpause "$PAUSED" >/dev/null 2>&1 || true; fi
  if [ -n "$WRITER_PID" ]; then kill "$WRITER_PID" >/dev/null 2>&1 || true; fi
  rm -rf "$BIG" "$BACKGROUND"
  "${COMPOSE[@]}" down -v --remove-orphans --timeout 3 >/dev/null 2>&1 || true
  echo "smoke: $([ "$code" -eq 0 ] && echo passed || echo failed) in $((SECONDS - started))s"
  exit "$code"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Polls a command until it succeeds: wait_for SECONDS WHAT COMMAND ARG...
wait_for() {
  local limit=$1 what=$2
  shift 2
  local deadline=$((SECONDS + limit))
  until "$@"; do
    [ "$SECONDS" -lt "$deadline" ] || fail "no $what in ${limit}s"
    sleep 0.5
  done
}

node_status() { curl -fsS -m 3 "http://$1:$HTTP_PORT/status" 2>/dev/null; }

reachable() { node_status "$1" >/dev/null; }

field() { jq -r ".$1 // empty" <<<"$2"; }

# The nodes at these addresses agree on one leader, in one term, and that leader is one of them and says so itself. Sets
# LEADER. The nodes that are not asked (a paused one) are not heard: one that follows a leader that is gone still names
# it, so the leader has to be among the nodes that answer.
agree() {
  local ip status leader="" term="" led=
  for ip in "$@"; do
    status=$(node_status "$ip") || return 1
    [ -n "$(field leader "$status")" ] || return 1
    [ -n "$leader" ] || leader=$(field leader "$status")
    [ -n "$term" ] || term=$(field term "$status")
    [ "$(field leader "$status")" = "$leader" ] || return 1
    [ "$(field term "$status")" = "$term" ] || return 1
    if [ "$(field node "$status")" = "$leader" ]; then
      [ "$(field role "$status")" = leader ] || return 1
      led=1
    fi
  done
  [ -n "$led" ] || return 1
  LEADER=$leader
}

# Every node has applied what the leader has committed, and the same of it.
caught_up() {
  local ip status applied="" commit=""
  for ip in "$@"; do
    status=$(node_status "$ip") || return 1
    [ -n "$applied" ] || applied=$(field applied "$status")
    [ -n "$commit" ] || commit=$(field commit "$status")
    [ "$(field applied "$status")" = "$applied" ] || return 1
    [ "$(field commit "$status")" = "$commit" ] || return 1
  done
  [ "$applied" = "$commit" ]
}

# The addresses of the nodes, on one line, to give as words.
addresses() {
  local name
  for name in "$@"; do printf '%s ' "${IP_OF[$name]}"; done
}

others_than() {
  local name
  for name in "${NODES[@]}"; do
    if [ "$name" != "$1" ]; then echo "$name"; fi
  done
}

# curl sets CODE and BODY.
call() {
  local method=$1 ip=$2 key=$3 out
  shift 3
  out=$(curl -s -m 8 -w '%{http_code}' -X "$method" "$@" "http://$ip:$HTTP_PORT/kv/$key") || out=000
  CODE=${out: -3}
  BODY=${out%???}
}

# What a 204 answered is what every node must read from then on: ACKED has the keys that are there, DELETED the ones
# that are not.
put_once() {
  call PUT "$1" "$2" --data-binary "$3"
  [ "$CODE" = 204 ] || return 1
  ACKED[$2]=$3
  unset "DELETED[$2]"
}

delete_once() {
  call DELETE "$1" "$2"
  [ "$CODE" = 204 ] || return 1
  unset "ACKED[$2]"
  DELETED[$2]=1
}

# The group may be electing (503, 504, 429 or no answer): a PUT is asked again until it is taken, which is safe, as
# a PUT of the same value twice leaves the same map.
put() {
  wait_for "$CALL_SECONDS" "PUT $2=$3 through $1" put_once "$@"
}

expect_get() {
  call GET "$1" "$2"
  [ "$CODE" = "$3" ] || fail "GET $2 on $1: $CODE, wanted $3 ($BODY)"
  [ "$CODE" != 200 ] || [ "$BODY" = "$4" ] || fail "GET $2 on $1: '$BODY', wanted '$4'"
}

get_is() {
  call GET "$1" "$2"
  [ "$CODE" = "$3" ] && { [ "$CODE" != 200 ] || [ "$BODY" = "$4" ]; }
}

expect_get_soon() {
  wait_for "$CALL_SECONDS" "GET $2 on $1 to be $3 ${4:-}" get_is "$@"
}

expect_code() {
  local want=$1
  shift
  call "$@"
  [ "$CODE" = "$want" ] || fail "$*: $CODE, wanted $want ($BODY)"
}

container_ip() { docker inspect -f "{{(index .NetworkSettings.Networks \"$NETWORK\").IPAddress}}" "$1"; }

# The nodes that run: one container each, the address on the compose network, and the name the node gives itself.
discover_nodes() {
  local container ip status
  for container in $("${COMPOSE[@]}" ps -q kv); do
    ip=$(container_ip "$container")
    wait_for 60 "status of $ip" reachable "$ip"
    status=$(node_status "$ip")
    NODES+=("$(field node "$status")")
    IP_OF[$(field node "$status")]=$ip
    CONTAINER_OF[$(field node "$status")]=$container
  done
  [ "${#NODES[@]}" -eq 3 ] || fail "${#NODES[@]} nodes run, wanted 3"
}

# A killed node that is started again has the same name, and so the same folder on the volume, but may have a new
# address. A node answers once it has met the others, so a group that is all down starts every container first.
await_node() {
  local name=$1 ip
  ip=$(container_ip "${CONTAINER_OF[$name]}")
  IP_OF[$name]=$ip
  wait_for 60 "status of $name at $ip" reachable "$ip"
  [ "$(field node "$(node_status "$ip")")" = "$name" ] || fail "the node at $ip is not $name"
}

# Docker may still hold the network of a container that was just killed ("Address already in use"): start asks again.
try_start() { docker start "$1" >/dev/null 2>"$START_ERROR"; }

start_container() { wait_for 20 "docker start of $1" try_start "${CONTAINER_OF[$1]}"; }

restart_node() {
  start_container "$1"
  await_node "$1"
}

# Every acknowledged key has its value on every node, and a deleted key is a 404 on every node. Each read is a
# linearizable one, so a node that did not have a commit would not say so.
verify_everywhere() {
  local name key
  for name in "${NODES[@]}"; do
    for key in "${!ACKED[@]}"; do
      expect_get_soon "${IP_OF[$name]}" "$key" 200 "${ACKED[$key]}"
    done
    for key in "${!DELETED[@]}"; do
      expect_get_soon "${IP_OF[$name]}" "$key" 404
    done
  done
}

# Puts keys through the nodes at these addresses until $BACKGROUND/stop is there, and lists the keys that were answered
# 204 in $BACKGROUND/acked; the others may or may not have been applied, which is the point.
write_in_background() {
  local n=0 ip
  while [ ! -e "$BACKGROUND/stop" ]; do
    for ip in "$@"; do
      n=$((n + 1))
      call PUT "$ip" "background$n" --data-binary "background write $n"
      if [ "$CODE" = 204 ]; then echo "$n" >>"$BACKGROUND/acked"; fi
      sleep 0.05
    done
  done
}

check_image_matches_version() {
  local version sha
  read -r version sha _ <AGENTICA_VERSION
  grep -q "^ARG AGENTICA_VERSION=$version\$" examples/kv/Dockerfile || fail "examples/kv/Dockerfile: not $version"
  grep -q "^ARG AGENTICA_SHA256=$sha\$" examples/kv/Dockerfile || fail "examples/kv/Dockerfile: not the sha256 of AGENTICA_VERSION"
}

command -v docker >/dev/null 2>&1 || { echo "smoke: docker is not installed" >&2; exit 2; }
docker info >/dev/null 2>&1 || { echo "smoke: the docker daemon does not answer" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "smoke: jq is not installed" >&2; exit 2; }
command -v curl >/dev/null 2>&1 || { echo "smoke: curl is not installed" >&2; exit 2; }
check_image_matches_version

step "up: build the image, start three nodes, wait for one leader"
"${COMPOSE[@]}" up -d --build >/dev/null
discover_nodes
wait_for "$GROUP_SECONDS" "one leader on every node" agree $(addresses "${NODES[@]}")
echo "   leader: $LEADER"
took

step "write through every node, read every key from every node"
i=0
for name in "${NODES[@]}"; do
  i=$((i + 1))
  put "${IP_OF[$name]}" "key$i" "value $i from $name"
done
for name in "${NODES[@]}"; do
  for i in 1 2 3; do
    expect_get "${IP_OF[$name]}" "key$i" 200 "value $i from ${NODES[$((i - 1))]}"
  done
done
expect_get "${IP_OF[${NODES[0]}]}" "missing" 404
took

step "pause the leader: the other two elect another, and the keys are there"
OLD_LEADER=$LEADER
PAUSED=${CONTAINER_OF[$OLD_LEADER]}
docker pause "$PAUSED" >/dev/null
mapfile -t SURVIVORS < <(others_than "$OLD_LEADER")
SURVIVOR_IPS=$(addresses "${SURVIVORS[@]}")
wait_for "$GROUP_SECONDS" "a new leader among the two that run" agree $SURVIVOR_IPS
[ "$LEADER" != "$OLD_LEADER" ] || fail "the paused node is still the leader"
echo "   new leader: $LEADER"
put "${IP_OF[${SURVIVORS[0]}]}" key4 "written while the leader is paused"
for name in "${SURVIVORS[@]}"; do
  for i in 1 2 3; do
    expect_get_soon "${IP_OF[$name]}" "key$i" 200 "value $i from ${NODES[$((i - 1))]}"
  done
  expect_get_soon "${IP_OF[$name]}" key4 200 "written while the leader is paused"
done
took

step "unpause: the old leader steps down and catches up"
docker unpause "$PAUSED" >/dev/null
PAUSED=
wait_for "$GROUP_SECONDS" "the old leader to follow the new one" agree $(addresses "${NODES[@]}")
[ "$(field role "$(node_status "${IP_OF[$OLD_LEADER]}")")" = follower ] || fail "the old leader does not follow"
wait_for "$GROUP_SECONDS" "the old leader to apply what it missed" caught_up $(addresses "${NODES[@]}")
expect_get "${IP_OF[$OLD_LEADER]}" key4 200 "written while the leader is paused"
took

step "cut a follower off the network: the majority still writes, and the follower catches up after"
CUT=$(others_than "$LEADER" | head -1)
PINNED=$CUT
CUT_CONTAINER=${CONTAINER_OF[$CUT]}
CUT_IP=${IP_OF[$CUT]}
docker network disconnect "$NETWORK" "$CUT_CONTAINER"
if reachable "$CUT_IP"; then fail "$CUT is still on the network"; fi
mapfile -t MAJORITY < <(others_than "$CUT")
put "${IP_OF[${MAJORITY[0]}]}" key5 "written while a follower is cut off"
put "${IP_OF[${MAJORITY[1]}]}" key6 "written through the other node"
for name in "${MAJORITY[@]}"; do
  expect_get_soon "${IP_OF[$name]}" key5 200 "written while a follower is cut off"
  expect_get_soon "${IP_OF[$name]}" key6 200 "written through the other node"
done
# The same address and the service name, as compose gave them: a node that finds its peers by that name is a node of it.
docker network connect --ip "$CUT_IP" --alias kv "$NETWORK" "$CUT_CONTAINER"
CUT=
# A node that was alone asked for votes in higher and higher terms, so the group may elect again once it is back.
wait_for "$GROUP_SECONDS" "one leader on every node again" agree $(addresses "${NODES[@]}")
wait_for "$GROUP_SECONDS" "the follower to apply what it missed" caught_up $(addresses "${NODES[@]}")
expect_get "$CUT_IP" key5 200 "written while a follower is cut off"
expect_get "$CUT_IP" key6 200 "written through the other node"
took

step "delete a key: 404 on every node, and the others stay"
wait_for "$CALL_SECONDS" "DELETE key1" delete_once "${IP_OF[${NODES[2]}]}" key1
for name in "${NODES[@]}"; do
  expect_get "${IP_OF[$name]}" key1 404
  expect_get "${IP_OF[$name]}" key2 200 "value 2 from ${NODES[1]}"
done
expect_code 204 DELETE "${IP_OF[${NODES[0]}]}" key1
took

step "kill a follower, write past its snapshot, start it again: it catches up with a snapshot"
FOLLOWER=$(others_than "$LEADER" | head -1)
docker kill "${CONTAINER_OF[$FOLLOWER]}" >/dev/null
mapfile -t UP < <(others_than "$FOLLOWER")
wait_for "$GROUP_SECONDS" "one leader among the two that run" agree $(addresses "${UP[@]}")
for i in $(seq 1 "$BULK_WRITES"); do
  put "${IP_OF[${UP[$((i % 2))]}]}" "bulk$i" "bulk write $i"
done
wait_for "$CALL_SECONDS" "DELETE key3" delete_once "${IP_OF[${UP[0]}]}" key3
restart_node "$FOLLOWER"
wait_for "$GROUP_SECONDS" "one leader on every node after the follower came back" agree $(addresses "${NODES[@]}")
wait_for "$GROUP_SECONDS" "the follower to apply what it missed" caught_up $(addresses "${NODES[@]}")
# `restored` logs once for a snapshot read from the disk (before the node serves) and once for each one that a leader
# sends: the follower was down for more commands than the log keeps after a snapshot, so it must have got one.
INSTALLED=$(docker logs "${CONTAINER_OF[$FOLLOWER]}" 2>&1 | awk '/serving/ { n = 0 } /restored a snapshot/ { n++ } END { print n + 0 }')
[ "$INSTALLED" -ge 1 ] || fail "$FOLLOWER did not install a snapshot from the leader"
verify_everywhere
took

step "kill the leader while writes go on, start it again: it comes back with its vote and its log"
OLD_LEADER=$LEADER
mapfile -t SURVIVORS < <(others_than "$OLD_LEADER")
: >"$BACKGROUND/acked"
write_in_background $(addresses "${SURVIVORS[@]}") &
WRITER_PID=$!
sleep 1
docker kill "${CONTAINER_OF[$OLD_LEADER]}" >/dev/null
wait_for "$GROUP_SECONDS" "a new leader among the two that run" agree $(addresses "${SURVIVORS[@]}")
sleep 2
restart_node "$OLD_LEADER"
wait_for "$GROUP_SECONDS" "one leader on every node after the old leader came back" agree $(addresses "${NODES[@]}")
touch "$BACKGROUND/stop"
wait "$WRITER_PID"
WRITER_PID=
while read -r n; do ACKED[background$n]="background write $n"; done <"$BACKGROUND/acked"
echo "   $(wc -l <"$BACKGROUND/acked") background writes were acknowledged"
wait_for "$GROUP_SECONDS" "every node to apply what it missed" caught_up $(addresses "${NODES[@]}")
verify_everywhere
took

step "kill all three nodes, start them again: nothing that was acknowledged is lost"
for name in "${NODES[@]}"; do docker kill "${CONTAINER_OF[$name]}" >/dev/null; done
# The node that was cut off asks for its own address, which Docker would give to any other that starts before it.
for name in "$PINNED" $(others_than "$PINNED"); do start_container "$name"; done
for name in "${NODES[@]}"; do await_node "$name"; done
wait_for "$GROUP_SECONDS" "one leader on every node after all of them came back" agree $(addresses "${NODES[@]}")
wait_for "$GROUP_SECONDS" "every node to apply the log" caught_up $(addresses "${NODES[@]}")
put "${IP_OF[${NODES[0]}]}" after_restart "written after all the nodes restarted"
verify_everywhere
took

step "bad requests"
expect_code 400 PUT "${IP_OF[${NODES[0]}]}" bad --data-binary $'\xff\xfe'
expect_code 400 GET "${IP_OF[${NODES[0]}]}" ""
expect_code 405 POST "${IP_OF[${NODES[0]}]}" key2
# A value of 1 MiB passes the limit of the HTTP server and does not fit a message of the group.
head -c 1048576 /dev/zero | tr '\0' x >"$BIG"
expect_code 413 PUT "${IP_OF[${NODES[0]}]}" big --data-binary @"$BIG"
took
