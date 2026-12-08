# The tests of the package with a count check and, for `smoke` and `it`, a RabbitMQ in Docker (docs/testing.md). The
# root Makefile does not read this file: `make test PACKAGES=amqp` there runs the fast tier as it does for every
# package, and never needs Docker.
#
# Each target fails when a test fails, is skipped or is not run, when a file fails to load, and when fewer tests run than
# the files hold or than MIN_*. A phase that adds tests raises the numbers, so a deleted test is noticed.
AGENTICA ?= $(shell cd .. && tools/agentica-for.sh amqp)
MIN_FAST := 204
MIN_SMOKE := 4
MIN_IT := 22

.PHONY: test smoke it it-clean

test:
	@it/run.sh fast "$(AGENTICA)" $(MIN_FAST)

smoke:
	@it/run.sh smoke "$(AGENTICA)" $(MIN_SMOKE)

it:
	@it/run.sh all "$(AGENTICA)" $(MIN_IT)

# The containers of runs that were killed (a run removes its own); AMQP_IT_KEEP=1 keeps one for debugging.
it-clean:
	@for c in $$(docker ps -aq --filter label=agentica-amqp-it); do docker rm -f -v $$c; done
