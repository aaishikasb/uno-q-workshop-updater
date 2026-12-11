#!/bin/bash
set -eu
cd "$(dirname "$0")"
case "${1:-}" in
    ''|*[!0-9]*|0) echo "Usage: ./uno-q.sh BOARD_COUNT" >&2; exit 2 ;;
esac
[ "$#" -eq 1 ] && [ "$1" -gt 0 ] || exit 2
[ -f .env ] || { echo "Create .env from .env.example first." >&2; exit 1; }
python3 unoq-cache.py --prepare
./uno-q-enroll.sh "$1"
exec ./uno-q-update.sh
