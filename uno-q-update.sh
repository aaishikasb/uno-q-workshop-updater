#!/bin/bash

set -u

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
cd "$SCRIPT_DIR"

REGISTRY_FILE="$SCRIPT_DIR/.unoq-devices.tsv"
UNOQ_SCRIPT="$SCRIPT_DIR/unoq-setup.sh"
PROPERTIES_FILE="$SCRIPT_DIR/properties.msgpack"
PROPERTIES_TARGET_PATH="/var/lib/arduino-app-cli/properties.msgpack"
PROPERTIES_STAGING_PATH="/home/arduino/.unoq-properties.msgpack"
LEGACY_EDGE_IMPULSE_APP_PATH="/home/arduino/ArduinoApps/example-arduino-app-lab-object-detection-using-flask"
ALL_CONNECTED=0
SYSTEM_ONLY=0

usage() {
    cat <<'EOF'
Usage: ./uno-q-update.sh [--all-connected] [--system-only]

Update all connected boards enrolled by uno-q-enroll.sh, in parallel.
Use --all-connected to update every connected ADB device without changing its
hostname (the compatibility behavior used before enrollment was added).
Use --system-only for already-provisioned boards: update Arduino's system
software without changing passwords, hostnames, Wi-Fi, or App Lab properties.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --all-connected) ALL_CONNECTED=1 ;;
        --system-only) SYSTEM_ONLY=1 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
    shift
done

if [ -f "$SCRIPT_DIR/.env" ]; then
    echo "Loading .env file..."
    set -a
    # shellcheck disable=SC1091
    . "$SCRIPT_DIR/.env"
    set +a
else
    echo ".env file not found." >&2
    exit 1
fi

if ! command -v adb >/dev/null 2>&1; then
    echo "ADB is required. On macOS: brew install android-platform-tools" >&2
    exit 1
fi
if ! adb start-server >/dev/null; then
    echo "Could not start the ADB server." >&2
    exit 1
fi
if [ ! -f "$UNOQ_SCRIPT" ]; then
    echo "Missing $UNOQ_SCRIPT" >&2
    exit 1
fi

# Reject corrupt caches before changing any board. Missing cache folders are fine.
if [ -d "$SCRIPT_DIR/image-cache" ] || [ -d "$SCRIPT_DIR/package-cache" ]; then
    python3 "$SCRIPT_DIR/unoq-cache.py" --verify || exit 1
fi

DEVICES=()
DEVICE_NAMES=()
OFFLINE_DEVICES=()
UNENROLLED_DEVICES=()

registry_name_for() {
    awk -F '\t' -v serial="$1" '$1 == serial { print $2; exit }' "$REGISTRY_FILE"
}

run_with_timeout() {
    local limit_seconds="$1"
    shift
    # The explicit stdin redirection is required for password/file streams.
    # Bash otherwise gives asynchronous commands /dev/null as standard input.
    "$@" <&0 &
    local command_pid=$!
    (
        # Reap the timer when canceled so it cannot hold the batch log pipe open.
        trap 'exit 0' TERM INT
        sleep "$limit_seconds" &
        timer_pid=$!
        trap 'kill "$timer_pid" 2>/dev/null || true; wait "$timer_pid" 2>/dev/null || true' EXIT
        wait "$timer_pid" || exit 0
        if kill -0 "$command_pid" 2>/dev/null; then
            echo "Command timed out after ${limit_seconds}s: $1" >&2
            kill -TERM "$command_pid" 2>/dev/null || true
            sleep 2
            kill -KILL "$command_pid" 2>/dev/null || true
        fi
    ) &
    local watchdog_pid=$!
    local status=0
    wait "$command_pid" || status=$?
    kill "$watchdog_pid" 2>/dev/null || true
    wait "$watchdog_pid" 2>/dev/null || true
    return "$status"
}

sudo_password_works() {
    local device="$1"
    local password="$2"
    printf '%s\n' "$password" | run_with_timeout 15 adb -s "$device" shell "sudo -S -k -p '' true" >/dev/null 2>&1
}

while IFS=$'\t' read -r serial state; do
    [ -n "$serial" ] || continue
    if [ "$state" != "device" ]; then
        OFFLINE_DEVICES+=("$serial:$state")
        continue
    fi

    board_name=""
    if [ "$ALL_CONNECTED" -eq 0 ] && [ -f "$REGISTRY_FILE" ]; then
        board_name=$(registry_name_for "$serial")
    fi
    if [ "$ALL_CONNECTED" -eq 1 ] || [ -n "$board_name" ]; then
        DEVICES+=("$serial")
        DEVICE_NAMES+=("$board_name")
    else
        UNENROLLED_DEVICES+=("$serial")
    fi
done < <(adb devices | awk 'NR > 1 && NF >= 2 { print $1 "\t" $2 }')

serial_is_targeted() {
    local wanted="$1"
    local candidate
    for candidate in "${DEVICES[@]}"; do
        [ "$candidate" = "$wanted" ] && return 0
    done
    return 1
}

if [ "$ALL_CONNECTED" -eq 0 ] && [ -s "$REGISTRY_FILE" ]; then
    MISSING_DEVICES=()
    while IFS=$'\t' read -r registered_serial registered_name; do
        [ -n "$registered_serial" ] || continue
        if ! serial_is_targeted "$registered_serial"; then
            MISSING_DEVICES+=("$registered_name ($registered_serial)")
        fi
    done < "$REGISTRY_FILE"

    if [ ${#MISSING_DEVICES[@]} -gt 0 ]; then
        echo "Not every enrolled board is connected and ready:" >&2
        for missing in "${MISSING_DEVICES[@]}"; do echo "  $missing" >&2; done
        echo "Reconnect the missing boards, or start a new registry for a smaller batch." >&2
        exit 1
    fi
fi

if [ ${#DEVICES[@]} -eq 0 ]; then
    if [ "$ALL_CONNECTED" -eq 0 ] && [ ! -s "$REGISTRY_FILE" ]; then
        echo "No enrolled devices. Run ./uno-q-enroll.sh first." >&2
    else
        echo "No connected enrolled UNO Q devices found." >&2
    fi
    if [ ${#OFFLINE_DEVICES[@]} -gt 0 ]; then
        echo "ADB devices needing attention: ${OFFLINE_DEVICES[*]}" >&2
    fi
    exit 1
fi

if [ ${#UNENROLLED_DEVICES[@]} -gt 0 ]; then
    echo "Skipping connected but unenrolled ADB device(s): ${UNENROLLED_DEVICES[*]}"
fi

echo "Connected update targets (${#DEVICES[@]}):"
for idx in "${!DEVICES[@]}"; do
    if [ -n "${DEVICE_NAMES[$idx]}" ]; then
        echo "  ${DEVICE_NAMES[$idx]} (${DEVICES[$idx]})"
    else
        echo "  ${DEVICES[$idx]} (hostname unchanged)"
    fi
done

if [ -z "${UNOQ_DEFAULT_PASSWORD:-}" ]; then
    echo "UNOQ_DEFAULT_PASSWORD must contain the shared board password." >&2
    exit 1
fi

REMOTE_SETUP_TIMEOUT_SECONDS=${UNOQ_REMOTE_SETUP_TIMEOUT_SECONDS:-10800}
case "$REMOTE_SETUP_TIMEOUT_SECONDS" in
    ''|*[!0-9]*|0)
        echo "UNOQ_REMOTE_SETUP_TIMEOUT_SECONDS must be a positive integer." >&2
        exit 1
        ;;
esac

if [ "$SYSTEM_ONLY" -eq 1 ]; then
    PASSWORD_FAILURES=()
    for idx in "${!DEVICES[@]}"; do
        device=${DEVICES[$idx]}
        if ! sudo_password_works "$device" "$UNOQ_DEFAULT_PASSWORD"; then
            PASSWORD_FAILURES+=("${DEVICE_NAMES[$idx]:-$device}")
        fi
    done
    if [ ${#PASSWORD_FAILURES[@]} -gt 0 ]; then
        echo "Shared password could not be verified on: ${PASSWORD_FAILURES[*]}" >&2
        echo "Freshly flashed boards need ./uno-q-update.sh once before maintenance updates." >&2
        exit 1
    fi
else
    MISSING_PASSWORD_HELPER=()
    for idx in "${!DEVICES[@]}"; do
        device=${DEVICES[$idx]}
        if ! run_with_timeout 15 adb -s "$device" shell "command -v arduino-passwd >/dev/null 2>&1"; then
            MISSING_PASSWORD_HELPER+=("${DEVICE_NAMES[$idx]:-$device}")
        fi
    done
    if [ ${#MISSING_PASSWORD_HELPER[@]} -gt 0 ]; then
        echo "Official first-run password helper missing on: ${MISSING_PASSWORD_HELPER[*]}" >&2
        echo "Flash those boards with the latest UNO Q Linux image before provisioning." >&2
        exit 1
    fi
fi

LABEL_WIDTH=0
for idx in "${!DEVICES[@]}"; do
    label=${DEVICE_NAMES[$idx]:-${DEVICES[$idx]}}
    width=$((${#label} + 2))
    [ "$width" -gt "$LABEL_WIDTH" ] && LABEL_WIDTH=$width
done

COLOR_RESET=$'\033[0m'
COLORS=($'\033[38;5;39m' $'\033[38;5;208m' $'\033[38;5;46m' $'\033[38;5;201m' $'\033[38;5;226m' $'\033[38;5;51m')
if [ ! -t 1 ]; then
    COLOR_RESET=""
    for idx in "${!COLORS[@]}"; do COLORS[$idx]=""; done
fi

log() {
    echo "$2"
}

stage_device() {
    local device="$1"
    local label="$2"

    if [ "$SYSTEM_ONLY" -eq 1 ]; then
        echo "[$label] Staging maintenance files..."
    else
        echo "[$label] Staging provisioning files..."
    fi
    run_with_timeout 60 adb -s "$device" push "$UNOQ_SCRIPT" /home/arduino/.unoq-setup.sh || return 1
    run_with_timeout 60 adb -s "$device" push "$SCRIPT_DIR/.env" /home/arduino/.env || return 1
    run_with_timeout 30 adb -s "$device" shell 'chmod 0700 /home/arduino/.unoq-setup.sh && chmod 0600 /home/arduino/.env' || return 1
    echo "[$label] Files staged."
}

change_password() {
    local device="$1"

    if sudo_password_works "$device" "$UNOQ_DEFAULT_PASSWORD"; then
        log "$device" "Shared password is already set."
        return 0
    fi

    log "$device" "Setting the shared arduino-user password..."
    if ! printf '%s' "$UNOQ_DEFAULT_PASSWORD" | adb -s "$device" shell "sudo -n /usr/local/bin/arduino-passwd"; then
        log "$device" "Password change command failed."
        return 1
    fi

    if ! sudo_password_works "$device" "$UNOQ_DEFAULT_PASSWORD"; then
        log "$device" "New password could not be verified."
        return 1
    fi
    log "$device" "Shared password set successfully."
}

process_device() {
    local device="$1"
    local board_name="$2"

    if [ "$SYSTEM_ONLY" -eq 1 ]; then
        log "$device" "Starting maintenance update..."
    else
        log "$device" "Starting provisioning workflow..."
        change_password "$device" || return 1

        if run_with_timeout 15 adb -s "$device" shell test -e "$LEGACY_EDGE_IMPULSE_APP_PATH"; then
            log "$device" "Removing the previously staged Edge Impulse app brick..."
            run_with_timeout 60 adb -s "$device" shell rm -rf -- "$LEGACY_EDGE_IMPULSE_APP_PATH" || return 1
        fi
    fi

    if [ -d "$SCRIPT_DIR/image-cache" ] || [ -d "$SCRIPT_DIR/package-cache" ]; then
        python3 "$SCRIPT_DIR/unoq-cache.py" "$device" || return 1
    fi

    remote_setup_argument="$board_name"
    if [ "$SYSTEM_ONLY" -eq 1 ]; then
        remote_setup_argument="--system-only"
    fi
    if ! run_with_timeout "$REMOTE_SETUP_TIMEOUT_SECONDS" \
        adb -s "$device" shell bash /home/arduino/.unoq-setup.sh "$remote_setup_argument"; then
        log "$device" "Remote setup failed."
        log "$device" "If the host timed out or was interrupted, the locked board-side setup may still be running; wait before rerunning."
        return 1
    fi

    if [ "$SYSTEM_ONLY" -eq 0 ] && [ -f "$PROPERTIES_FILE" ]; then
        log "$device" "Installing Arduino App Lab properties..."
        run_with_timeout 60 adb -s "$device" push "$PROPERTIES_FILE" "$PROPERTIES_STAGING_PATH" >/dev/null || return 1
        if ! printf '%s\n' "$UNOQ_DEFAULT_PASSWORD" | run_with_timeout 60 \
            adb -s "$device" shell "sudo -S -p '' install -m 0644 '$PROPERTIES_STAGING_PATH' '$PROPERTIES_TARGET_PATH'"; then
            log "$device" "Could not install properties file."
            return 1
        fi
        run_with_timeout 30 adb -s "$device" shell rm -f "$PROPERTIES_STAGING_PATH" || return 1
    fi
    log "$device" "Update workflow completed successfully."
}

echo "Staging files to ${#DEVICES[@]} device(s), one at a time..."
FAILED_STAGING=()
for idx in "${!DEVICES[@]}"; do
    device=${DEVICES[$idx]}
    label=${DEVICE_NAMES[$idx]:-$device}
    if ! stage_device "$device" "$label"; then
        FAILED_STAGING+=("$label")
    fi
done
if [ ${#FAILED_STAGING[@]} -gt 0 ]; then
    echo "File staging failed for: ${FAILED_STAGING[*]}" >&2
    echo "No on-board updates were started. Check USB power/cables and rerun." >&2
    exit 1
fi

if [ "$SYSTEM_ONLY" -eq 1 ]; then
    echo "Starting parallel maintenance update across ${#DEVICES[@]} device(s)..."
else
    echo "Starting parallel provisioning across ${#DEVICES[@]} device(s)..."
fi
PIDS=()
for idx in "${!DEVICES[@]}"; do
    device=${DEVICES[$idx]}
    board_name=${DEVICE_NAMES[$idx]}
    label=${board_name:-$device}
    color=${COLORS[$((idx % ${#COLORS[@]}))]}
    (
        set -o pipefail
        process_device "$device" "$board_name" 2>&1 | while IFS= read -r line || [ -n "$line" ]; do
            printf "%b%-*s%b %s\n" "$color" "$LABEL_WIDTH" "[$label]" "$COLOR_RESET" "$line"
        done
    ) &
    PIDS+=("$!")
done

SUCCESSFUL_DEVICES=()
FAILED_DEVICES=()
for idx in "${!PIDS[@]}"; do
    label=${DEVICE_NAMES[$idx]:-${DEVICES[$idx]}}
    if wait "${PIDS[$idx]}"; then
        SUCCESSFUL_DEVICES+=("$label")
    else
        FAILED_DEVICES+=("$label")
    fi
done

echo ""
echo "Update summary:"
echo "  Success (${#SUCCESSFUL_DEVICES[@]}): ${SUCCESSFUL_DEVICES[*]:-none}"
echo "  Failed  (${#FAILED_DEVICES[@]}): ${FAILED_DEVICES[*]:-none}"

[ ${#FAILED_DEVICES[@]} -eq 0 ] || exit 1
echo "All device updates completed."
