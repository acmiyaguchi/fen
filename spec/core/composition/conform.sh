#!/bin/sh
set -eu
export FEN_SPEC_CONFORM_CORRUPT=
if [ "${1-}" = "--negative" ]; then
  export FEN_SPEC_CONFORM_CORRUPT=1
  exec fennel scripts/test/run-tests.fnl spec/core/composition/conform_test.fnl
fi
"${QUINT:-quint}" test spec/core/composition/allowed.qnt
exec fennel scripts/test/run-tests.fnl spec/core/composition/conform_test.fnl \
  spec/core/composition/policy_test.fnl \
  spec/core/composition/edges_test.fnl \
  spec/core/composition/reverse_test.fnl \
  spec/core/composition/variable_test.fnl \
  spec/core/composition/exits_test.fnl \
  spec/core/composition/failure_test.fnl
