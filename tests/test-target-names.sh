#!/bin/bash
set -eu
SCRIPT_DIR=$(cd "$(dirname "$0")/.." && pwd)
REGISTRY_FILE=$(mktemp)
trap 'rm -f "$REGISTRY_FILE"' EXIT
printf 'serial-1\tOld-Name\n' > "$REGISTRY_FILE"
adb() { printf 'List of devices attached\nserial-1\tdevice\nserial-2\tdevice\n'; }
eval "$(sed -n '/^registry_name_for() {/,/^}/p' "$SCRIPT_DIR/uno-q-update.sh")"
selection=$(sed -n '/^while IFS=.*read -r serial state; do/,/^done < /p' "$SCRIPT_DIR/uno-q-update.sh")
for ALL_CONNECTED in 0 1; do
    DEVICES=() DEVICE_NAMES=() OFFLINE_DEVICES=() UNENROLLED_DEVICES=()
    eval "$selection"
    if [ "$ALL_CONNECTED" -eq 0 ]; then
        [ "${#DEVICES[@]}" -eq 1 ]
        [ "${DEVICE_NAMES[0]}" = Old-Name ]
        [ "${UNENROLLED_DEVICES[0]}" = serial-2 ]
    else
        [ "${#DEVICES[@]}" -eq 2 ]
        [ -z "${DEVICE_NAMES[0]}" ]
        [ -z "${DEVICE_NAMES[1]}" ]
    fi
done
echo 'Target naming checks passed.'
