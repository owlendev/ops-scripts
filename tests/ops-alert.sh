#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # checks are code in single quotes, run later (they use rc)
# Runs apps/ops-alert with stand-ins for curl, journalctl and the audit: what it sends,
# that the token isn't in curl's arguments, and that the audit only reports what's new.
# Also app_backups_stale (lib/common.sh), which the audit uses. Nothing outside a temp folder.
#
#   tests/ops-alert.sh          (exit code 0 = all passed)
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$T/args"; cat >> "$T/stdin"
[[ ! -e "$T/offline" ]] || { echo "curl: (6) Could not resolve host" >&2; exit 6; }
STUB
cat > "$T/bin/journalctl" <<'STUB'
#!/usr/bin/env bash
printf 'secret=hunter2\nFAIL Couldn'"'"'t copy volume db\n     How to fix: Check free space\n'
STUB
printf '#!/bin/sh\nexit 0\n' > "$T/bin/systemctl"
printf '#!/bin/sh\ncat "$T/audit.json"\nexit 1\n' > "$T/audit"
chmod +x "$T/bin/"* "$T/audit"
printf 'ALERTS_URL=https://ntfy.example/topic\nALERTS_TOKEN=tk_abc\n' > "$T/env"
export PATH="$T/bin:$PATH" T OPS_ALERT_CONF="$T/env" OPS_ALERT_STATE="$T/state" OPS_ALERT_AUDIT="$T/audit"

FAILS=0
expect() { if eval "$2"; then printf '  ok    %s\n' "$1"; else printf '  FAIL  %s\n' "$1"; sed 's/^/        | /' "$T/out" "$T/args" "$T/stdin"; FAILS=$((FAILS + 1)); fi; }
run() { : > "$T/args"; : > "$T/stdin"; "$ROOT/apps/ops-alert" "$@" > "$T/out" 2>&1; rc=$?; }
audit() { # id... that fail
  { for i in "$@"; do printf '{"type":"check","id":"%s","status":"fail","message":"%s is broken"}\n' "$i" "$i"; done
    echo '{"type":"check","id":"fine","status":"pass","message":"ok"}'; echo '{"type":"summary"}'; } > "$T/audit.json"
}

echo "ops-alert against stand-ins in $T"
run test
expect "test: sends to the topic" '[[ $rc == 0 ]] && grep -q "url = \"https://ntfy.example/topic\"" "$T/stdin"'
expect "token: sent, but not in curl's arguments" 'grep -q "Bearer tk_abc" "$T/stdin" && ! grep -q "tk_abc\|ntfy.example" "$T/args"'
run send 'A "quoted" title' '@/etc/passwd'
expect "send: quotes escaped, text sent as it is" 'grep -qF "A \\\"quoted\\\" title" "$T/stdin" && grep -q -- "--data-raw @/etc/passwd" "$T/args"'
run unit ops-app-backup
expect "unit: says what failed and why" 'grep -q "nightly app backup failed" "$T/stdin" && grep -q "copy volume db" "$T/args" && grep -q "Check free space" "$T/args"'
expect "unit: other log lines aren't sent" '! grep -q hunter2 "$T/args" "$T/stdin"'

audit system.disk; run audit
expect "audit: a new problem is sent" '[[ $rc == 0 ]] && grep -q "system.disk is broken" "$T/args"'
run audit
expect "audit: the same problem isn't sent again" '[[ $rc == 0 && ! -s "$T/args" ]]'
audit system.disk proxy.caddy; run audit
expect "audit: only the new one is sent" 'grep -q "proxy.caddy is broken" "$T/args" && ! grep -q "system.disk is broken" "$T/args"'
audit; run audit
expect "audit: says when all is well again" 'grep -q "passes again" "$T/stdin"'
run audit
expect "audit: nothing fails: silent" '[[ $rc == 0 && ! -s "$T/args" ]]'
touch "$T/offline"; audit ssh.password; run audit
expect "offline: fails and says so" '[[ $rc != 0 ]] && grep -q "Could not resolve host" "$T/out" && grep -q "^status=failed" "$T/state/last"'
rm "$T/offline"; run audit
expect "offline before: the problem is sent next time" '[[ $rc == 0 ]] && grep -q "ssh.password is broken" "$T/args"'
echo '{"type":"section"}' > "$T/audit.json"; run audit
expect "audit that didn't finish: fails" '[[ $rc != 0 ]] && grep -q "didn.t finish" "$T/out"'
run status
expect "status: hides the topic" 'grep -q "https://ntfy.example/…" "$T/out" && ! grep -q "example/topic" "$T/out"'

# shellcheck source=../lib/common.sh
. "$ROOT/lib/common.sh"
mkdir -p "$T/apps/"{fresh,old,never,new,_proxy,notes} "$T/bk/"{fresh,old}
touch "$T/apps/"{fresh,new,_proxy}/compose.yml "$T/bk/fresh/a.tar.gz"
touch -d '3 days ago' "$T/apps/"{old,never}/compose.yml "$T/bk/old/a.tar.gz"
stale="$(app_backups_stale "$T/apps" "$T/bk")"
expect "app_backups_stale: old and never, not fresh, new or other folders" '[[ "$stale" == "never old" ]]'

echo
if (( FAILS )); then echo "$FAILS check(s) failed"; exit 1; fi
echo "All checks passed"
