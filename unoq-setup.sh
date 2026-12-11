#!/bin/bash

set -u

SYSTEM_ONLY=0
REQUESTED_HOSTNAME=""
case "${1:-}" in
    --system-only) SYSTEM_ONLY=1 ;;
    '') ;;
    *) REQUESTED_HOSTNAME="$1" ;;
esac

# ── Timer & error tracking ────────────────────────────────────────────────────
monotonic_seconds() {
    if [ -r /proc/uptime ]; then
        cut -d. -f1 /proc/uptime
    else
        date +%s
    fi
}

START_TIME=$(monotonic_seconds)
ERRORS=()

log() {
    echo "[UNOQ-SETUP] $1"
}

add_error() {
    ERRORS+=("$1")
    log "ERROR: $1"
}

print_summary() {
    END_TIME=$(monotonic_seconds)
    ELAPSED=$((END_TIME - START_TIME))
    MINS=$((ELAPSED / 60))
    SECS=$((ELAPSED % 60))
    echo ""
    echo "╔══════════════════════════════════════════════════╗"
    echo "║              UNOQ-SETUP SUMMARY                  ║"
    echo "╠══════════════════════════════════════════════════╣"
    printf "║  Total time : %02dm %02ds%-32s║\n" "$MINS" "$SECS" ""
    if [ ${#ERRORS[@]} -eq 0 ]; then
        echo "║  Status     : SUCCESS                            ║"
    else
        printf "║  Status     : FAILED (%d error(s))%-17s║\n" "${#ERRORS[@]}" ""
        echo "╠══════════════════════════════════════════════════╣"
        echo "║  Errors:                                         ║"
        for ERR in "${ERRORS[@]}"; do
            printf "║    • %-44s║\n" "$ERR"
        done
    fi
    echo "╚══════════════════════════════════════════════════╝"
}

finish_setup() {
    local status=$?
    if [ "$status" -ne 0 ] && [ ${#ERRORS[@]} -eq 0 ]; then
        add_error "Setup stopped with exit status $status"
    fi
    print_summary
}

trap finish_setup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Keep a host-side timeout or Ctrl-C from allowing a second setup to overlap an
# update that is still running on the board. Child processes inherit this file
# descriptor, so the lock remains held even if the ADB client disconnects.
SETUP_LOCK_FILE=/tmp/unoq-workshop-setup.lock
exec 9>"$SETUP_LOCK_FILE"
if ! flock -n 9; then
    add_error "Another UNO Q setup is already running on this board"
    exit 1
fi

# ── Load environment variables ────────────────────────────────────────────────
if [ -f /home/arduino/.env ]; then
    log "Loading /home/arduino/.env file..."
    set -a
    . /home/arduino/.env
    set +a
else
    log "/home/arduino/.env file not found."
fi

CURRENT_USER=$(whoami)
log "Current user: $CURRENT_USER"
if [ "$CURRENT_USER" != "arduino" ]; then
    add_error "Current user is not arduino, this device is too far out of date or the user has been modified. Please flash the latest image from https://docs.arduino.cc/tutorials/uno-q/update-image/ and run this setup script again."
    exit 1
fi

log "Updating PATH..."
export PATH=$PATH:/usr/bin:/bin:/usr/local/bin

# ADB exports the Android default /data/local/tmp, but UNO Q runs Debian and
# that directory does not exist. Arduino CLI inherits TMPDIR and otherwise
# reports the misleading "Some indexes could not be updated" error.
export TMPDIR=/tmp

# A maintenance update deliberately leaves hostname and networking alone. A
# freshly flashed board must go through the full provisioner once.
if [ "$SYSTEM_ONLY" -eq 0 ]; then
    log "Checking WiFi credentials..."
    if [ -z "${UNOQ_WIFI_SSID:-}" ] || [ -z "${UNOQ_WIFI_PASSWORD:-}" ]; then
        add_error "UNOQ_WIFI_SSID and UNOQ_WIFI_PASSWORD environment variables must be set."
        exit 1
    fi

# ── Hostname ──────────────────────────────────────────────────────
if [ -n "$REQUESTED_HOSTNAME" ]; then
    case "$REQUESTED_HOSTNAME" in
        .*|*.|*..*|-*|*-|*.-*|*-.*|*[!A-Za-z0-9.-]*)
            add_error "Invalid hostname: $REQUESTED_HOSTNAME"
            exit 1
            ;;
    esac
    if [ ${#REQUESTED_HOSTNAME} -gt 63 ]; then
        add_error "Hostname is longer than 63 characters"
        exit 1
    fi
    log "Setting hostname to $REQUESTED_HOSTNAME..."
    if [ "$(hostname)" != "$REQUESTED_HOSTNAME" ]; then
        if sudo -n hostnamectl set-hostname "$REQUESTED_HOSTNAME" 2>/dev/null; then
            :
        elif [ -n "${UNOQ_DEFAULT_PASSWORD:-}" ] && printf '%s\n' "$UNOQ_DEFAULT_PASSWORD" | sudo -S -p '' hostnamectl set-hostname "$REQUESTED_HOSTNAME"; then
            :
        else
            add_error "Could not set hostname to $REQUESTED_HOSTNAME"
            exit 1
        fi
    fi
fi

# ── WiFi ──────────────────────────────────────────────────────────────────────
log "Checking if WiFi is already connected..."
CURRENT_SSID=$(nmcli -t -f active,ssid dev wifi | grep '^yes:' | cut -d':' -f2)
if [ "$CURRENT_SSID" = "$UNOQ_WIFI_SSID" ]; then
    log "Already connected to WiFi SSID: $UNOQ_WIFI_SSID"
else
    log "Connecting to WiFi..."
    WIFI_RETRY_MAX=3
    WIFI_RETRY_DELAY=3
    WIFI_ATTEMPT=1
    WIFI_CONNECTED=0

    while [ "$WIFI_ATTEMPT" -le "$WIFI_RETRY_MAX" ]; do
        WIFI_OUTPUT=$(nmcli dev wifi connect "$UNOQ_WIFI_SSID" password "$UNOQ_WIFI_PASSWORD" 2>&1)
        WIFI_EXIT_CODE=$?

        if [ "$WIFI_EXIT_CODE" -eq 0 ]; then
            WIFI_CONNECTED=1
            break
        fi

        if echo "$WIFI_OUTPUT" | grep -Fq "No Wi-Fi device found."; then
            log "No Wi-Fi device found (attempt ${WIFI_ATTEMPT}/${WIFI_RETRY_MAX}); retrying in ${WIFI_RETRY_DELAY}s..."
            sleep "$WIFI_RETRY_DELAY"
            WIFI_ATTEMPT=$((WIFI_ATTEMPT + 1))
            continue
        fi

        add_error "WiFi connection failed: $WIFI_OUTPUT"
        break
    done

    if [ "$WIFI_CONNECTED" -ne 1 ]; then
        if [ "$WIFI_ATTEMPT" -gt "$WIFI_RETRY_MAX" ]; then
            add_error "WiFi connection failed after ${WIFI_RETRY_MAX} attempts: No Wi-Fi device found."
        fi
        exit 1
    fi
fi

# ── DNS ───────────────────────────────────────────────────────────────────────
log "Setting DNS to Google DNS (updates weren't working without this)..."
CON_NAME=$(nmcli -t -f NAME connection show --active | head -n 1)
nmcli connection modify "$CON_NAME" ipv4.dns "8.8.8.8"
nmcli connection up "$CON_NAME"

log "Testing DNS resolution..."
nslookup downloads.arduino.cc || log "DNS resolution failed, please check network settings."

else
    log "Maintenance mode: preserving hostname and network configuration."
fi

# ── Wait for internet ─────────────────────────────────────────────────────────
log "Waiting for internet connectivity (HTTP check)..."
MAX_WAIT=60
COUNT=0
until curl -s --max-time 5 --head https://downloads.arduino.cc > /dev/null 2>&1; do
    COUNT=$((COUNT + 1))
    if [ "$COUNT" -ge "$MAX_WAIT" ]; then
        add_error "Internet connectivity timeout after ${MAX_WAIT}s"
        exit 1
    fi
    log "Not reachable yet, retrying... (${COUNT}/${MAX_WAIT})"
    sleep 1
done
log "Internet connectivity confirmed."

# ── System update ─────────────────────────────────────────────────────────────
# Some early UNO Q images pin alsa-ucm-conf from trixie-backports without
# pinning the matching ALSA library packages. In that state Arduino's updater
# selects alsa-ucm-conf 1.2.16 but libasound2t64 1.2.14, and APT exits 100.
# Align just the affected ALSA packages when that exact failure is detected.
repair_alsa_mismatch() {
    log "Repairing mismatched ALSA packages from trixie-backports..."
    if [ -z "${UNOQ_DEFAULT_PASSWORD:-}" ]; then
        add_error "Cannot repair ALSA packages because UNOQ_DEFAULT_PASSWORD is not set"
        return 1
    fi
    if ! printf '%s\n' "$UNOQ_DEFAULT_PASSWORD" | \
        sudo -S -p '' apt-get install -y -t trixie-backports \
        alsa-ucm-conf libasound2t64; then
        add_error "Could not repair the early-image ALSA dependency mismatch"
        return 1
    fi
    log "ALSA dependency mismatch repaired."
}

# Catch the mismatch before the main update when the board already has fresh
# APT indexes. On a factory image the indexes may still be stale, so the update
# retry loop below also recognizes and repairs the same error after it appears.
log "Checking for the early-image ALSA dependency mismatch..."
ALSA_APT_CHECK=$(apt-get -s install --only-upgrade -y alsa-ucm-conf libasound2t64 2>&1)
ALSA_APT_CHECK_STATUS=$?
if [ "$ALSA_APT_CHECK_STATUS" -ne 0 ] && \
   echo "$ALSA_APT_CHECK" | grep -Fq "alsa-ucm-conf : Depends: libasound2t64"; then
    repair_alsa_mismatch
fi

if [ ${#ERRORS[@]} -gt 0 ]; then
    exit 1
fi

log "Running arduino-app-cli system update..."

# arduino-app-cli can emit a terminal error event and still exit zero
# after printing a successful completion message. Preserve its live output, but also
# inspect it so an APT/update failure cannot be reported as setup success.
run_system_update() {
    local update_log
    local command_status
    update_log=$(mktemp "${TMPDIR:-/tmp}/unoq-system-update.XXXXXX") || return 1

    arduino-app-cli system update --yes 2>&1 | tee "$update_log"
    command_status=${PIPESTATUS[0]}
    LAST_UPDATE_ALSA_MISMATCH=0
    LAST_UPDATE_NETWORK_FAILURE=0

    if grep -Eq '^(Error: .*\[[A-Z_]+_ERROR\][[:space:]]*$|\[error\]([[:space:]]|$))' "$update_log"; then
        command_status=1
    fi
    if grep -Fq "alsa-ucm-conf : Depends: libasound2t64" "$update_log"; then
        LAST_UPDATE_ALSA_MISMATCH=1
        command_status=1
    fi
    if grep -Fxq "no internet connectivity" "$update_log"; then
        LAST_UPDATE_NETWORK_FAILURE=1
        command_status=1
    fi
    rm -f "$update_log"
    return "$command_status"
}

UPDATE_RETRY_MAX=3
UPDATE_ATTEMPT=1
UPDATE_SUCCEEDED=0
LAST_UPDATE_ALSA_MISMATCH=0
LAST_UPDATE_NETWORK_FAILURE=0
CONNECTIVITY_RETRIES_LEFT=6
while [ "$UPDATE_ATTEMPT" -le "$UPDATE_RETRY_MAX" ]; do
    if run_system_update; then
        UPDATE_SUCCEEDED=1
        break
    fi
    log "System update failed (attempt ${UPDATE_ATTEMPT}/${UPDATE_RETRY_MAX})."
    # The CLI's short connectivity probe can fail even while Wi-Fi works.
    if [ "$LAST_UPDATE_NETWORK_FAILURE" -eq 1 ] && [ "$CONNECTIVITY_RETRIES_LEFT" -gt 0 ]; then
        CONNECTIVITY_RETRIES_LEFT=$((CONNECTIVITY_RETRIES_LEFT - 1))
        log "Connectivity check failed; retrying in 10 seconds (${CONNECTIVITY_RETRIES_LEFT} extra checks remain)."
        sleep 10
        continue
    fi
    if [ "$LAST_UPDATE_ALSA_MISMATCH" -eq 1 ]; then
        log "The updater refreshed APT indexes and exposed the early-image ALSA mismatch."
        repair_alsa_mismatch || break
    fi
    UPDATE_ATTEMPT=$((UPDATE_ATTEMPT + 1))
    if [ "$UPDATE_ATTEMPT" -le "$UPDATE_RETRY_MAX" ]; then
        log "Retrying system update in 10 seconds..."
        sleep 10
    fi
done
if [ "$UPDATE_SUCCEEDED" -ne 1 ]; then
    add_error "arduino-app-cli system update failed after ${UPDATE_RETRY_MAX} attempts"
fi

verify_system_packages() {
    local audit
    audit=$(printf '%s\n' "${UNOQ_DEFAULT_PASSWORD:-}" | sudo -S -p '' dpkg --audit) || return 1
    if [ -n "$audit" ]; then
        log "$audit"
        return 1
    fi
    [ "$(dpkg-query -W -f='${db:Status-Status}' arduino-unoq 2>/dev/null)" = installed ]
}

if [ "$UPDATE_SUCCEEDED" -eq 1 ] && ! verify_system_packages; then
    add_error "Package verification failed: check dpkg --audit and the arduino-unoq package before retrying"
fi

if [ ${#ERRORS[@]} -gt 0 ]; then
    exit 1
fi
