#!/usr/bin/env bash
# Runs the tests of the package and checks their count: it/run.sh fast|smoke|all AGENTICA MIN.
#
# - fast: test/, with no Docker.
# - smoke: it/smoke_test.agc on a RabbitMQ that this script starts in Docker.
# - all: the smoke tests, then the other files of it/, on the same broker.
#
# The container has a random port on 127.0.0.1 and a user of its own, and it is removed when the script ends, whatever
# the way (a failure, a timeout, Ctrl-C). The tests find the broker in AMQP_TEST_URL.
set -euo pipefail

# The digest is the one of the multi-arch index of 4.2.9-alpine (read from Docker Hub on 2026-12-07). A new 4.x minor
# is a change of this line and a new recording of test/support/recorded.agc.
IMAGE=rabbitmq:4.2.9-alpine@sha256:260a1a45e055e8481ca5665bc4468e94b094200f6a58f11e3be0839adf702011
READY_SECONDS=90
# The steps of a test: the default of `agentica test`, and for the file that moves a thousand messages through a real
# broker (it takes 5 000 000) ten times that.
MAX_STEPS=1000000
OVERFLOW_MAX_STEPS=10000000
OVERFLOW_FILE=it/overflow_test.agc
RUN_SECONDS=${AMQP_IT_TIMEOUT:-600}
USAGE="usage: it/run.sh fast|smoke|all AGENTICA MIN"

mode=${1:?$USAGE}
agentica=${2:?$USAGE}
min=${3:?$USAGE}
cd "$(dirname "$0")/.."
# A program that a test starts (`agentica` by name) runs on the same version.
case $agentica in
  */*) export PATH="${agentica%/*}:$PATH" ;;
esac

name=
output=
# The end of the whole run (seconds since the epoch), set when the first `agentica test` starts.
run_deadline=
cleanup() {
  local code=$?
  trap - EXIT
  kill $(jobs -p) 2>/dev/null || true
  if [ -n "$name" ]; then
    if [ "$code" -ne 0 ]; then docker logs --tail 100 "$name" >&2 || true; fi
    if [ "${AMQP_IT_KEEP:-}" = 1 ]; then
      echo "kept the container $name; remove it with: docker rm -f -v $name" >&2
    else
      docker rm -f -v "$name" >/dev/null 2>&1 || true
    fi
  fi
  if [ -n "$output" ]; then rm -f "$output"; fi
  exit "$code"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

fail() {
  echo "amqp it: $*" >&2
  exit 1
}

# The tests of the files: the number of their `def test_`.
count_tests() {
  local n
  n=$(cat "$@" | grep -c '^def test_' || true)
  echo "$n"
}

# Runs `agentica test` on the files and requires the numbers that a good run has.
run_tests() {
  local label=$1 floor=$2 jobs=$3
  shift 3
  local expected
  expected=$(count_tests "$@")
  [ "$expected" -gt 0 ] || fail "$label: the files hold no tests"
  output=$(mktemp)
  [ -n "$run_deadline" ] || run_deadline=$(($(date +%s) + RUN_SECONDS))
  local left=$((run_deadline - $(date +%s)))
  [ "$left" -gt 0 ] || fail "$label: the run is over its limit of $RUN_SECONDS seconds"
  # `timeout` is not on every machine (macOS): without it a run has no limit but the one of each test.
  local run=(agentica test --jobs "$jobs" --max-steps "$MAX_STEPS" --test-timeout-ms 60000 "$@")
  if command -v timeout >/dev/null 2>&1; then run=(timeout "$left" "${run[@]}"); fi
  # In the background and waited for, so that a signal to this script is handled at once (the trap stops the run)
  # and not when the run ends. The trap stops it by killing `timeout`, which forwards TERM to `agentica test`; without
  # `timeout` it kills `agentica test` itself.
  "${run[@]}" 2>&1 | tee "$output" &
  wait $! || true
  local summary
  summary=$(grep -E '^[0-9]+ passed, ' "$output" | tail -1 || true)
  [ -n "$summary" ] || fail "$label: agentica test printed no summary (a crash, or the limit of $RUN_SECONDS seconds for the whole run)"
  local passed failed skipped missed errors
  read -r passed failed skipped missed errors <<<"$(echo "$summary" | grep -oE '[0-9]+' | head -5 | tr '\n' ' ')"
  [ "$failed" -eq 0 ] || fail "$label: $failed failed"
  [ "$skipped" -eq 0 ] || fail "$label: $skipped skipped, and a skipped test tests nothing"
  [ "$missed" -eq 0 ] || fail "$label: $missed not executed"
  [ "$errors" -eq 0 ] || fail "$label: $errors file errors"
  [ "$passed" -eq "$expected" ] || fail "$label: $passed tests ran, the files hold $expected"
  [ "$passed" -ge "$floor" ] || fail "$label: $passed tests ran, under the $floor that MIN asks for"
  rm -f "$output"
  output=
  echo "amqp $label: $passed tests passed (the files hold $expected, at least $floor)"
}

start_broker() {
  command -v docker >/dev/null 2>&1 || { echo "amqp it: docker is not installed" >&2; exit 2; }
  docker info >/dev/null 2>&1 || { echo "amqp it: the docker daemon does not answer" >&2; exit 2; }
  if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
    docker pull "$IMAGE" >/dev/null || docker pull "$IMAGE" >/dev/null || fail "cannot pull $IMAGE"
  fi

  local user=amqp password port
  password=$(head -c 12 /dev/urandom | od -An -tx1 | tr -d ' \n')
  name="amqp-it-$$-$RANDOM"
  # The default user (guest) is refused from outside the container, so the run has a user of its own.
  docker run -d --name "$name" --label agentica-amqp-it=1 -p 127.0.0.1::5672 \
    -e RABBITMQ_DEFAULT_USER="$user" -e RABBITMQ_DEFAULT_PASS="$password" "$IMAGE" >/dev/null
  port=$(docker port "$name" 5672/tcp | head -1 | sed 's/.*://')
  [ -n "$port" ] || fail "no port for the broker"
  wait_for_broker "$port"
  export AMQP_TEST_URL="amqp://$user:$password@127.0.0.1:$port/%2F"
}

# Ready is: the port of the host answers the protocol header with a method frame (the first octet is 1, which is
# `connection.start`), a check with no client of ours, and the broker says its ports are up. The second check runs as
# the user of the broker: a root that runs it while the container starts leaves an Erlang cookie that it cannot read.
wait_for_broker() {
  local port=$1 deadline=$(($(date +%s) + READY_SECONDS))
  while [ "$(date +%s)" -lt "$deadline" ]; do
    [ "$(docker inspect -f '{{.State.Running}}' "$name")" = true ] || fail "the broker container stopped"
    if speaks_amqp "$port" && ports_up; then return 0; fi

    sleep 1
  done

  fail "the broker did not answer in $READY_SECONDS seconds"
}

ports_up() {
  docker exec -u rabbitmq "$name" rabbitmq-diagnostics -q check_port_connectivity >/dev/null 2>&1
}

speaks_amqp() {
  local first
  first=$(
    (
      exec 3<>"/dev/tcp/127.0.0.1/$1" || exit 1
      printf 'AMQP\000\000\011\001' >&3
      IFS= read -r -n 1 -t 3 -u 3 octet || true
      printf '%s' "$octet" | od -An -tx1 | tr -d ' \n'
    ) 2>/dev/null
  ) || return 1
  [ "$first" = 01 ]
}

case "$mode" in
  fast)
    run_tests fast "$min" 4 test/*_test.agc test/*/*_test.agc
    ;;
  smoke)
    start_broker
    run_tests smoke "$min" 2 it/smoke_test.agc
    ;;
  all)
    start_broker
    smoke_count=$(count_tests it/smoke_test.agc)
    run_tests smoke "$smoke_count" 2 it/smoke_test.agc
    overflow_count=$(count_tests "$OVERFLOW_FILE")
    others=()
    for file in it/*_test.agc; do
      if [ "$file" != it/smoke_test.agc ] && [ "$file" != "$OVERFLOW_FILE" ]; then others+=("$file"); fi
    done
    run_tests it "$((min - smoke_count - overflow_count))" 2 "${others[@]}"
    MAX_STEPS=$OVERFLOW_MAX_STEPS
    run_tests overflow "$overflow_count" 1 "$OVERFLOW_FILE"
    ;;
  *)
    fail "the mode is fast, smoke or all, not $mode"
    ;;
esac
