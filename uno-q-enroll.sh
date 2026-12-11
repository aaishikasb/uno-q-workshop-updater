#!/bin/bash

set -eu

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REGISTRY_FILE="$SCRIPT_DIR/.unoq-devices.tsv"
PREVIOUS_REGISTRY_FILE="$SCRIPT_DIR/.unoq-devices.previous.tsv"
NAME_PREFIX="${UNOQ_NAME_PREFIX:-uno-q-}"
NAME_START="${UNOQ_NAME_START:-1}"
NAME_WIDTH="${UNOQ_NAME_WIDTH:-2}"
TARGET_COUNT="${1:-0}"

usage() {
    cat <<'EOF'
Usage: ./uno-q-enroll.sh [count]

Watch for UNO Q boards and assign each new ADB serial a name. The optional count
is the desired total size of the current batch. Leave enrolled boards connected,
then press Ctrl-C (or provide count) before running the updater.

If none of the previous batch's boards are connected when enrollment starts,
that registry is archived and a new batch begins automatically.

Optional environment variables:
  UNOQ_NAME_PREFIX  Suggested-name prefix (default: uno-q-)
  UNOQ_NAME_START   First sequence number (default: 1)
  UNOQ_NAME_WIDTH   Zero-padding width (default: 2)
EOF
}

case "$TARGET_COUNT" in
    -h|--help) usage; exit 0 ;;
    ''|*[!0-9]*) echo "Count must be a non-negative integer." >&2; exit 2 ;;
esac
case "$NAME_START" in ''|*[!0-9]*) echo "UNOQ_NAME_START must be an integer." >&2; exit 2 ;; esac
case "$NAME_WIDTH" in ''|*[!0-9]*) echo "UNOQ_NAME_WIDTH must be an integer." >&2; exit 2 ;; esac

if [ ! -t 0 ]; then
    echo "Enrollment needs an interactive terminal." >&2
    exit 1
fi

if ! command -v adb >/dev/null 2>&1; then
    echo "ADB is required. On macOS: brew install android-platform-tools" >&2
    exit 1
fi

is_registered() {
    awk -F '\t' -v serial="$1" '$1 == serial { found=1 } END { exit !found }' "$REGISTRY_FILE"
}
name_is_registered() {
    awk -F '\t' -v name="$1" '$2 == name { found=1 } END { exit !found }' "$REGISTRY_FILE"
}
valid_hostname() {
    case "$1" in ''|.*|*.|*..*|-*|*-|*.-*|*-.*|*[!A-Za-z0-9.-]*) return 1 ;; esac
    [ ${#1} -le 63 ]
}
device_is_ready() {
    local wanted="$1"
    adb devices 2>/dev/null | awk -v serial="$wanted" \
        'NR > 1 && $1 == serial && $2 == "device" { found=1 } END { exit !found }'
}
next_default_name() {
    local number=$NEXT_DEFAULT_NUMBER
    local candidate
    while :; do
        candidate=$(printf "%s%0*d" "$NAME_PREFIX" "$NAME_WIDTH" "$number")
        if ! name_is_registered "$candidate"; then
            printf '%s\n' "$candidate"
            return
        fi
        number=$((number + 1))
    done
}
finish() {
    echo ""
    echo "Enrollment stopped. Registry: $REGISTRY_FILE"
    echo "Run ./uno-q-update.sh when all boards are connected."
    exit 130
}
trap 'finish' INT TERM

echo "UNO Q enrollment watcher"
echo "Plug in one new/fresh board at a time and keep it connected."

if [ "$TARGET_COUNT" -gt 0 ]; then
    echo "Waiting until $TARGET_COUNT board(s) are enrolled..."
else
    echo "Press Ctrl-C when the batch is ready."
fi

if ! adb start-server >/dev/null; then
    echo "Could not start the ADB server." >&2
    exit 1
fi

touch "$REGISTRY_FILE"
CONNECTED_REGISTERED=0
while IFS=$'\t' read -r serial state; do
    [ "$state" = "device" ] || continue
    if is_registered "$serial"; then
        CONNECTED_REGISTERED=$((CONNECTED_REGISTERED + 1))
    fi
done < <(adb devices | awk 'NR > 1 && NF >= 2 { print $1 "\t" $2 }')

if [ -s "$REGISTRY_FILE" ] && [ "$CONNECTED_REGISTERED" -eq 0 ]; then
    cp "$REGISTRY_FILE" "$PREVIOUS_REGISTRY_FILE"
    : > "$REGISTRY_FILE"
    echo "Started a new batch; the previous registry was archived at $PREVIOUS_REGISTRY_FILE."
    SESSION_COUNT=0
else
    SESSION_COUNT=$(awk -F '\t' 'NF >= 2 { count++ } END { print count+0 }' "$REGISTRY_FILE")
    if [ "$SESSION_COUNT" -gt 0 ]; then
        echo "Resuming the current batch with $SESSION_COUNT enrolled board(s)."
    fi
fi

NEXT_DEFAULT_NUMBER=$((NAME_START + SESSION_COUNT))
if [ "$TARGET_COUNT" -gt 0 ] && [ "$SESSION_COUNT" -ge "$TARGET_COUNT" ]; then
    echo "Current batch already contains $SESSION_COUNT board(s)."
    echo "Run ./uno-q-update.sh to update the connected batch in parallel."
    trap - INT TERM
    exit 0
fi

if [ -z "${UNOQ_NAME_PREFIX:-}" ]; then
    read -r -p "Naming convention [uno-q-xx]: " pattern
    pattern=${pattern:-uno-q-xx}
    digits=${pattern##*[!x]}
    NAME_PREFIX=${pattern%"$digits"}
    case "$digits" in ''|*[!x]*) echo "End the pattern with lowercase x placeholders." >&2; exit 2 ;; esac
    NAME_WIDTH=${#digits}
fi
if [ "$NAME_WIDTH" -gt 63 ] || ! valid_hostname "$(next_default_name)"; then
    echo "Choose a hostname pattern with valid dot-separated labels and at most 63 characters." >&2
    exit 2
fi

while :; do
    while IFS=$'\t' read -r serial state; do
        [ "$state" = "device" ] || continue
        [ -n "$serial" ] || continue
        is_registered "$serial" && continue

        echo ""
        echo "New board detected: $serial"
        board_name=$(next_default_name)
        valid_hostname "$board_name" || { echo "Generated hostname too long." >&2; exit 1; }
        device_is_ready "$serial" || continue
        printf '%s\t%s\n' "$serial" "$board_name" >> "$REGISTRY_FILE"
        SESSION_COUNT=$((SESSION_COUNT + 1))
        NEXT_DEFAULT_NUMBER=$((NEXT_DEFAULT_NUMBER + 1))
        echo "Enrolled $serial as $board_name. Label the physical board now."

        if [ "$TARGET_COUNT" -gt 0 ] && [ "$SESSION_COUNT" -ge "$TARGET_COUNT" ]; then
            echo ""
            echo "Enrolled $TARGET_COUNT board(s)."
            echo "Run ./uno-q-update.sh to update the connected batch in parallel."
            trap - INT TERM
            exit 0
        fi
    done < <(adb devices | awk 'NR > 1 && NF >= 2 { print $1 "\t" $2 }')
    sleep 1
done
