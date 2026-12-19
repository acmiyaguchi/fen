#!/bin/sh
# Runs this domain's conformance tests for check-spec; see spec/README.md#conformance.
# conform_test.fnl replays the core pass (replay.qnt); command_test.fnl replays
# the whole /reload command (command.qnt).
# --negative replays each against its wrong model, and both must then fail.
set -eu
export FEN_SPEC_CONFORM_CORRUPT=
if [ "${1-}" = "--negative" ]; then
  FEN_SPEC_CONFORM_CORRUPT=1
  replay_status=0
  command_status=0
  fennel scripts/test/run-tests.fnl spec/core/reload/conform_test.fnl || replay_status=$?
  fennel scripts/test/run-tests.fnl spec/core/reload/command_test.fnl || command_status=$?
  [ "$replay_status" -ne 0 ] && [ "$command_status" -ne 0 ] && exit 1
  exit 0
fi
exec fennel scripts/test/run-tests.fnl spec/core/reload/conform_test.fnl spec/core/reload/command_test.fnl
