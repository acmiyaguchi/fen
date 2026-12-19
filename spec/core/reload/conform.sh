#!/bin/sh
set -eu
export FEN_SPEC_CONFORM_CORRUPT=
if [ "${1-}" = "--negative" ]; then
  export FEN_SPEC_CONFORM_CORRUPT=1
fi
exec fennel scripts/test/run-tests.fnl spec/core/reload/conform_test.fnl
