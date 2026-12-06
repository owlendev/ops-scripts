#!/usr/bin/env bash
# Prints one hash of the UI's source (tui/*.go, go.mod, go.sum). ./ops keeps it
# next to the binary and rebuilds or redownloads when the checkout's hash differs,
# so a `git pull` that changes the UI gets the new UI. build.sh and the release
# workflow write the same hash, so all three must use this script.
set -euo pipefail
cd "$(dirname "$0")"
LC_ALL=C
cat ./*.go go.mod go.sum | sha256sum | cut -d' ' -f1
