#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # checks are code in single quotes, run later (they use rc)
# Runs apps/ops-restic with a stand-in for restic that only records its arguments, to
# check which folders, excludes and retention it passes, and that it refuses to write
# to the system disk when the USB drive isn't mounted. Nothing outside a temp folder.
#
#   tests/ops-restic.sh          (exit code 0 = all passed)
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/data/photos" "$T/backups"
printf '#!/usr/bin/env bash\necho "restic $*" >> %q\n' "$T/calls.log" > "$T/bin/restic"
# findmnt stand-in: the repository's folder is on its own drive unless $T/no-usb exists.
printf '#!/usr/bin/env bash\nif [ -e %q ]; then echo /; else echo /mnt/usb; fi\n' "$T/no-usb" > "$T/bin/findmnt"
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH" OPS_RESTIC_CONF="$T/env" OPS_RESTIC_STATE="$T/last"
cat > "$T/env" <<CONF
RESTIC_REPOSITORY=$T/usb/restic
RESTIC_PASSWORD_FILE=$T/password
OPS_RESTIC_PATHS="$T/data $T/backups $T/missing"
OPS_RESTIC_EXCLUDE="$T/data/cache"
OPS_RESTIC_KEEP="--keep-daily 3"
CONF

FAILS=0
expect() { if eval "$2"; then printf '  ok    %s\n' "$1"; else printf '  FAIL  %s\n' "$1"; FAILS=$((FAILS + 1)); fi; }

echo "ops-restic against a stand-in restic in $T"
"$ROOT/apps/ops-restic" backup > "$T/out" 2>&1; rc=$?
expect "backup: finishes" '[[ $rc == 0 ]]' || sed 's/^/        | /' "$T/out"
expect "backup: copies the folders that exist" 'grep -q "restic backup .* $T/data $T/backups\$" "$T/calls.log"'
expect "backup: warns about the missing one" 'grep -q "missing doesn.t exist here" "$T/out"'
expect "backup: passes excludes" 'grep -q -- "--exclude $T/data/cache" "$T/calls.log"'
expect "backup: removes old copies with RESTIC_KEEP" 'grep -q "restic forget --tag ops .* --keep-daily 3 --prune" "$T/calls.log"'
expect "backup: records success" 'grep -q "^status=ok" "$T/last"'

: > "$T/calls.log"; touch "$T/no-usb"
"$ROOT/apps/ops-restic" backup > "$T/out" 2>&1; rc=$?
expect "USB drive not mounted: refuses" '[[ $rc != 0 ]] && grep -q "isn.t on a mounted drive" "$T/out"'
expect "USB drive not mounted: restic not run" '[[ ! -s "$T/calls.log" ]]'
expect "USB drive not mounted: records the failure" 'grep -q "^status=failed" "$T/last"'
rm -f "$T/no-usb"

"$ROOT/apps/ops-restic" restore latest / > "$T/out" 2>&1; rc=$?
expect "restore over / refused" '[[ $rc != 0 ]]'
"$ROOT/apps/ops-restic" restore latest "$T/r" "$T/data/photos" > "$T/out" 2>&1
expect "restore: into a folder, only the path asked for" 'grep -q "restic restore latest --target $T/r --include $T/data/photos" "$T/calls.log"'

echo
if (( FAILS )); then echo "$FAILS check(s) failed"; exit 1; fi
echo "All checks passed"
