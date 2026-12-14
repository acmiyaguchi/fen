#!/bin/sh
# Runs this domain's conformance tests for check-spec; see spec/README.md#conformance.
# --negative selects the wrong model and must exit nonzero.
set -eu
export SPEC_REPLAY_TRACES=${SPEC_REPLAY_TRACES:-300}
export FEN_SPEC_CONFORM_CORRUPT=
[ "${1-}" = "--negative" ] && FEN_SPEC_CONFORM_CORRUPT=1
exec fennel scripts/test/run-tests.fnl spec/wire/proofs/refs/conform_test.fnl
