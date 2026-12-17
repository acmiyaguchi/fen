#!/bin/sh
# Runs this domain's conformance tests for check-spec; see spec/README.md#conformance.
# --negative corrupts every file's observations (a fractional cap reported as
# zero, a finished result dropped, results reported in finish order) and must
# exit nonzero.
set -eu
export FEN_SPEC_CONFORM_CORRUPT=
[ "${1-}" = "--negative" ] && FEN_SPEC_CONFORM_CORRUPT=1
exec fennel scripts/test/run-tests.fnl spec/core/batch/plan_conform_test.fnl \
  spec/core/batch/machine_conform_test.fnl spec/core/batch/agent_conform_test.fnl
