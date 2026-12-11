#!/bin/bash
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
eval "$(sed -n '/^verify_system_packages() {/,/^}/p' "$ROOT/unoq-setup.sh")"
log() { :; }
sudo() { [ "$1 $2 $3" = '-S -p ' ] || return 1; shift 3; "$@"; }
dpkg() { printf '%s' "$AUDIT"; return "$AUDIT_STATUS"; }
dpkg-query() { printf '%s' "$PACKAGE_STATE"; }
AUDIT='' AUDIT_STATUS=0 PACKAGE_STATE=installed
verify_system_packages
AUDIT='unfinished package'
if verify_system_packages; then exit 1; fi
AUDIT='' AUDIT_STATUS=1
if verify_system_packages; then exit 1; fi
AUDIT_STATUS=0 PACKAGE_STATE=unpacked
if verify_system_packages; then exit 1; fi
PACKAGE_STATE=''
if verify_system_packages; then exit 1; fi
echo 'Package health checks passed.'
