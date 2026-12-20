#!/bin/sh
# Runs this domain's conformance test for check-spec; see spec/README.md#conformance.
# conform_test.fnl replays random loader-model traces and conform.qnt's named
# scenarios through the real /reload, and rejects two seeded loader faults.
# --negative replays traces of a model whose failed owner keeps its swapped
# modules, and the replay must then fail.
set -eu
export SPEC_REPLAY_TRACES="${SPEC_REPLAY_TRACES:-100}"
export FEN_SPEC_CONFORM_CORRUPT=
if [ "${1-}" = "--negative" ]; then
  FEN_SPEC_CONFORM_CORRUPT=1
  SPEC_REPLAY_TRACES=20
fi
exec fennel scripts/test/run-tests.fnl spec/core/reload/proofs/loader/conform_test.fnl
