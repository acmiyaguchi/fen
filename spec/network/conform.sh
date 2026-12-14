#!/bin/sh
# Runs this domain's conformance tests for check-spec; see spec/README.md#conformance.
# --negative selects the wrong model and must exit nonzero.
set -eu
SPEC_NETWORK_MAIN=${SPEC_NETWORK_MAIN:-current}
if [ "${1-}" = "--negative" ]; then
  if [ "$SPEC_NETWORK_MAIN" = unfixed ]; then
    SPEC_NETWORK_MAIN=current
  else
    SPEC_NETWORK_MAIN=unfixed
  fi
fi
export SPEC_NETWORK_MAIN
export SPEC_REPLAY_TRACES=${SPEC_REPLAY_TRACES:-200}
export SPEC_REPLAY_TRACES_NOCANCEL=${SPEC_REPLAY_TRACES_NOCANCEL:-100}
exec fennel scripts/test/run-tests.fnl spec/network/replay_test.fnl \
  spec/network/producer_test.fnl
