#!/bin/bash
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
definitions='ERRORS=(); START_TIME=0
monotonic_seconds() { echo 0; }
log() { :; }'
for function in add_error print_summary finish_setup; do
    definitions="$definitions
$(sed -n "/^${function}() {/,/^}/p" "$ROOT/unoq-setup.sh")"
done
for status in 0 7 143; do
    actual=0
    output=$(bash -c "$definitions
trap finish_setup EXIT
exit $status") || actual=$?
    [ "$actual" -eq "$status" ]
    if [ "$status" -eq 0 ]; then
        [[ "$output" = *SUCCESS* ]]
    else
        [[ "$output" = *FAILED* ]]
        [[ "$output" != *SUCCESS* ]]
    fi
done
echo 'Exit summary checks passed.'
