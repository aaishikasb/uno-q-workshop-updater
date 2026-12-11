#!/bin/bash

set -u

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)

case "${1:-}" in
    -h|--help)
        cat <<'EOF'
Usage: ./uno-q-bulk-update.sh [--all-connected]

Run Arduino system maintenance in parallel on previously provisioned boards.
By default, every board in the current enrollment registry must be connected.
Use --all-connected to target all connected ADB devices instead.

Freshly flashed boards must first be provisioned with ./uno-q-update.sh.
EOF
        exit 0
        ;;
esac

exec "$SCRIPT_DIR/uno-q-update.sh" --system-only "$@"
