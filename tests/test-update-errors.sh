#!/bin/bash
set -eu

SCRIPT_DIR=$(cd "$(dirname "$0")/.." && pwd)
# Load only the log-checking function; never execute board setup in this test.
eval "$(sed -n '/^run_system_update() {/,/^}/p' "$SCRIPT_DIR/unoq-setup.sh")"

arduino-app-cli() {
    printf '%s\n' "$MOCK_OUTPUT"
    return "$MOCK_STATUS"
}

check() {
    local expected="$1"
    MOCK_STATUS="$2"
    MOCK_OUTPUT="$3"
    local actual=0
    run_system_update >/dev/null || actual=$?
    if [ "$actual" -ne "$expected" ]; then
        printf 'Expected status %s, got %s for %s\n' "$expected" "$actual" "$MOCK_OUTPUT" >&2
        exit 1
    fi
}

check 0 0 '[done] Upgrade completed successfully'
check 1 0 $'[error] Error running upgrade command\n[done] Upgrade completed successfully'
check 1 0 'Error: upgrade failed [APT_ERROR]'
check 7 7 'Command failed'
check 1 0 'no internet connectivity'
[ "$LAST_UPDATE_NETWORK_FAILURE" -eq 1 ]
check 0 0 '[log] No errors found'
[ "$LAST_UPDATE_NETWORK_FAILURE" -eq 0 ]
check 1 0 'alsa-ucm-conf : Depends: libasound2t64'
[ "$LAST_UPDATE_ALSA_MISMATCH" -eq 1 ]

# Exercise the retry loop without sleeping or touching a board.
log() { :; }
sleep() { :; }
run_system_update() {
    CALLS=$((CALLS + 1))
    LAST_UPDATE_ALSA_MISMATCH=0
    LAST_UPDATE_NETWORK_FAILURE=1
    [ "$CALLS" -ge "$SUCCEED_AT" ]
}
loop=$(sed -n '/^UPDATE_RETRY_MAX=3/,/^done$/p' "$SCRIPT_DIR/unoq-setup.sh")
CALLS=0 SUCCEED_AT=7
eval "$loop"
[ "$UPDATE_SUCCEEDED" -eq 1 ]
[ "$UPDATE_ATTEMPT" -eq 1 ]
CALLS=0 SUCCEED_AT=100
eval "$loop"
[ "$UPDATE_SUCCEEDED" -eq 0 ]
[ "$CALLS" -eq 9 ]
echo 'Update error checks passed.'
