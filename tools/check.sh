#!/usr/bin/env bash
# The checks CI runs (.github/workflows/checks.yml), runnable on your laptop:
#
#   tools/check.sh            everything
#   tools/check.sh scripts    bash syntax, shellcheck, tests/*.sh
#   tools/check.sh go         gofmt and go vet for the UI
#
# Needs shellcheck (pacman/apt install shellcheck, or: pip install shellcheck-py) and Go.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

what="${1:-all}"
fails=0
say() { printf '\n== %s\n' "$1"; }
bad() { echo "FAILED: $1"; fails=$((fails + 1)); }

scripts=(ops bootstrap.sh setup.sh lib/common.sh modules/*.sh checks/*.sh proxmox/*.sh
         apps/ops-app apps/ops-restic apps/ops-alert tools/*.sh tui/*.sh tests/*.sh)

if [[ "$what" == all || "$what" == scripts ]]; then
  say "bash -n (syntax)"
  for f in "${scripts[@]}"; do bash -n "$f" || bad "bash -n $f"; done

  say "shellcheck (warnings and errors)"
  if command -v shellcheck >/dev/null; then
    # One process per script, as many at once as there are CPUs.
    printf '%s\n' "${scripts[@]}" | xargs -P "$(getconf _NPROCESSORS_ONLN)" -n 1 shellcheck -x -S warning || bad shellcheck
  else
    bad "shellcheck isn't installed (pacman -S shellcheck, apt install shellcheck, or pip install shellcheck-py)"
  fi

  for t in tests/*.sh; do
    say "$t"
    "$t" || bad "$t"
  done
fi

if [[ "$what" == all || "$what" == go ]]; then
  say "gofmt and go vet (tui/)"
  if command -v go >/dev/null; then
    unformatted="$(cd tui && gofmt -l .)"
    [[ -z "$unformatted" ]] || bad "gofmt: run gofmt -w on: $unformatted"
    (cd tui && go vet ./...) || bad "go vet"
  else
    bad "Go isn't installed"
  fi
fi

echo
if (( fails )); then echo "$fails check(s) failed"; exit 1; fi
echo "All checks passed"
