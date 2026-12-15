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
# restic stand-in: records its arguments; "restore" writes one file under --target/--include
# (none when $T/empty-snapshot exists).
cat > "$T/bin/restic" <<STUB
#!/usr/bin/env bash
echo "restic \$*" >> $(printf '%q' "$T/calls.log")
if [[ "\$1" == restore && ! -e $(printf '%q' "$T/empty-snapshot") ]]; then
  while (( \$# )); do
    case "\$1" in --target) tgt="\$2"; shift ;; --include) inc="\$2"; shift ;; esac; shift
  done
  mkdir -p "\$tgt\$inc" && echo data > "\$tgt\$inc/file"
fi
exit 0
STUB
# findmnt stand-in: the repository's folder is on its own drive unless $T/no-usb exists.
printf '#!/usr/bin/env bash\nif [ -e %q ]; then echo /; else echo /mnt/usb; fi\n' "$T/no-usb" > "$T/bin/findmnt"
chmod +x "$T/bin/"*
mkdir -p "$T/tmp"
export PATH="$T/bin:$PATH" OPS_RESTIC_CONF="$T/env" OPS_RESTIC_STATE="$T/last" \
  OPS_RESTIC_TEST_STATE="$T/drill" OPS_RESTIC_TMP="$T/tmp"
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

: > "$T/calls.log"
"$ROOT/apps/ops-restic" test-restore > "$T/out" 2>&1; rc=$?
expect "test-restore: finishes" '[[ $rc == 0 ]]' || sed 's/^/        | /' "$T/out"
expect "test-restore: the app backups by default, verified" 'grep -q "restic restore latest --target $T/tmp/ops-restic-test.* --include $T/backups --verify" "$T/calls.log"'
expect "test-restore: records how it went" 'grep -q "^status=ok" "$T/drill" && grep -q "1 files" "$T/drill"'
expect "test-restore: deletes what it restored" '[[ -z "$(ls -A "$T/tmp")" ]]'
"$ROOT/apps/ops-restic" test-restore "$T/data/photos" > "$T/out" 2>&1
expect "test-restore: a folder given" 'grep -q -- "--include $T/data/photos --verify" "$T/calls.log"'
touch "$T/empty-snapshot"
"$ROOT/apps/ops-restic" test-restore > "$T/out" 2>&1; rc=$?
expect "test-restore: nothing came back: fails" '[[ $rc != 0 ]] && grep -q "holds nothing" "$T/out"'
expect "test-restore: records the failure" 'grep -q "^status=failed" "$T/drill"'
rm -f "$T/empty-snapshot"
"$ROOT/apps/ops-restic" status > "$T/out" 2>&1
expect "status: shows the last drill" 'grep -q "Last restore drill: .* failed" "$T/out"'

echo
if (( FAILS )); then echo "$FAILS check(s) failed"; exit 1; fi
echo "All checks passed"
