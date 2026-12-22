#!/bin/sh
# Runs this domain's conformance tests for check-spec; see spec/README.md#conformance.
# --negative corrupts both files' observations (a fractional cap reported as
# zero, results reported in finish order) and must exit nonzero.
set -eu
export FEN_SPEC_CONFORM_CORRUPT=
[ "${1-}" = "--negative" ] && FEN_SPEC_CONFORM_CORRUPT=1
exec fennel scripts/test/run-tests.fnl spec/core/batch/plan_conform_test.fnl \
  spec/core/batch/agent_conform_test.fnl
