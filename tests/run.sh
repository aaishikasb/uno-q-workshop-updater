#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
for script in ./*.sh tests/*.sh; do
    bash -n "$script"
done
for test in tests/test-*.sh; do
    bash "$test"
done
for test in tests/test-*.py; do
    python3 "$test"
done
