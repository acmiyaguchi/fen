#!/bin/sh
# Runs this domain's conformance tests for check-spec; see spec/README.md#conformance.
# --negative selects the wrong model and must exit nonzero.
set -eu
export SPEC_REPLAY_TRACES=${SPEC_REPLAY_TRACES:-300}
export SPEC_WIRE_MAIN=${SPEC_WIRE_MAIN:-current}
export FEN_SPEC_CONFORM_CORRUPT=
if [ "${1-}" = "--negative" ]; then
  FEN_SPEC_CONFORM_CORRUPT=1
  if [ "$SPEC_WIRE_MAIN" = current ]; then
    SPEC_WIRE_MAIN=unfixed
  else
    SPEC_WIRE_MAIN=current
  fi
  table_status=0
  lifecycle_status=0
  fennel scripts/test/run-tests.fnl spec/wire/table_test.fnl || table_status=$?
  fennel scripts/test/run-tests.fnl spec/wire/lifecycle_test.fnl || lifecycle_status=$?
  [ "$table_status" -ne 0 ] && [ "$lifecycle_status" -ne 0 ] && exit 1
  exit 0
fi
exec fennel scripts/test/run-tests.fnl spec/wire/table_test.fnl spec/wire/lifecycle_test.fnl
