#!/bin/sh
# Runs this domain's conformance tests for check-spec; see spec/README.md#conformance.
# --negative selects the missing tool result and must exit nonzero.
set -eu
export FEN_SPEC_CONFORM_CORRUPT=
[ "${1-}" = "--negative" ] && FEN_SPEC_CONFORM_CORRUPT=1
exec fennel scripts/test/run-tests.fnl spec/core/turn/conform_test.fnl
