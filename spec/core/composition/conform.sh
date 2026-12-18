#!/bin/sh
set -eu
export FEN_SPEC_CONFORM_CORRUPT=
[ "${1-}" = "--negative" ] && FEN_SPEC_CONFORM_CORRUPT=1
exec fennel scripts/test/run-tests.fnl spec/core/composition/conform_test.fnl \
  spec/core/composition/edges_test.fnl \
  spec/core/composition/variable_test.fnl \
  spec/core/composition/exits_test.fnl \
  spec/core/composition/failure_test.fnl
