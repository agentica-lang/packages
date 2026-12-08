# The smoke test of the replicated KV example on real containers (examples/kv/smoke.sh, which needs docker, curl and
# jq). The root Makefile does not read this file: `make test PACKAGES=raft` there runs the tests of the package, as it
# does for every package, and never needs Docker.
.PHONY: smoke

smoke:
	@examples/kv/smoke.sh
