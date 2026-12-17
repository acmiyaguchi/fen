#!/bin/sh
# check-spec invokes this launcher with --negative to expose an empty abort.
set -eu
export FEN_SPEC_CONFORM_CORRUPT=
[ "${1-}" = "--negative" ] && FEN_SPEC_CONFORM_CORRUPT=1
exec fennel scripts/test/run-tests.fnl spec/core/context/conform_test.fnl
