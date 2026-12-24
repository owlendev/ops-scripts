#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # checks are code in single quotes, run later (they use rc)
# Runs ops-app update, rollback and auto on an app from a real Git repository, with
# stand-ins for docker and curl: a version whose file "health" says "bad" answers HTTP 500.
# Also: outdated, the "# ops-app:" hints in .env.example, one job at a time, and the audit's
# list of apps without a recent backup. Nothing outside a temp folder.
#
#   tests/ops-app-git.sh          (exit code 0 = all passed)
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/apps/_proxy/conf/sites" "$T/backups" "$T/tpl" "$T/src"
APP="$T/apps/site"
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
echo "docker $*" >> "$T/calls.log"
case "$1 ${2:-}" in
  "inspect "*) echo true ;;
  "compose config") if [[ -e image.json ]]; then cat image.json; elif [[ " $* " == *" --services "* ]]; then echo web
                    else echo '{"name":"site","services":{"web":{"build":{"context":"."},"expose":["8080"]}}}'; fi ;;
  "image inspect") [[ "$3" == new:1 ]] && exit 1; echo "x@sha256:aaa" ;;
  "buildx imagetools") case "$4" in
      off:1) exit 1 ;; fresh:1|nextcloud:32-apache|nextcloud:33-apache) echo sha256:aaa ;; stale:1) echo sha256:bbb ;; *) exit 1 ;; esac ;;
  "compose up") [[ ! -e no-build ]] || exit 1 ;;
esac
exit 0
STUB
cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
if [[ "$(cat "$T/apps/site/health")" == bad ]]; then printf 500; else printf 200; fi
STUB
printf '#!/bin/sh\necho "systemctl $*" >> "$T/calls.log"\n' > "$T/bin/systemctl"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"   # the waits between tries
chmod +x "$T/bin/"*
cat > "$T/conf" <<CONF
APPS_DIR=$T/apps
APPS_DOMAIN=home.internal
TEMPLATES_DIR=$T/tpl
APPS_BACKUP_DIR=$T/backups
CONF
export PATH="$T/bin:$PATH" T OPS_APP_CONF="$T/conf" OPS_APP_TEST=1 OPS_APP_NO_UI=1
export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name test; git config --global user.email test@example.com
git config --global init.defaultBranch main

FAILS=0
expect() { if eval "$2"; then printf '  ok    %s\n' "$1"; else printf '  FAIL  %s\n' "$1"; sed 's/^/        | /' "$T/out" | tail -20; FAILS=$((FAILS + 1)); fi; }
run() { : > "$T/calls.log"; "$ROOT/apps/ops-app" "$@" > "$T/out" 2>&1; rc=$?; }
push() { echo "$1" > "$T/src/health"; echo "$2" > "$T/src/version"; git -C "$T/src" add -A; git -C "$T/src" commit -qm "$2"; }   # health version
version() { cat "$APP/version"; }

echo "ops-app update, rollback and auto on a Git app in $T"
git init -q "$T/src"
printf 'services:\n  web:\n    build: .\n' > "$T/src/compose.yml"
echo .env > "$T/src/.gitignore"
cat > "$T/src/.env.example" <<'ENV'
SECRET_KEY=
# The key that signs links
# ops-app: secret
LINK_SIGNER=
# ops-app: url
WHERE_AM_I=
# From the provider's site
# ops-app: skip
PARTNER_PASSWORD=
UNKNOWN=
ENV
push good v1

run deploy site "$T/src"
expect "deploy: finishes" '[[ $rc == 0 && "$(version)" == v1 ]]'
expect "hints: secret is generated" 'grep -qE "^LINK_SIGNER=.{20,}" "$APP/.env"'
expect "hints: url gets the app address" 'grep -q "^WHERE_AM_I=https://site.home.internal$" "$APP/.env"'
expect "hints: skip leaves it empty" 'grep -q "^PARTNER_PASSWORD=$" "$APP/.env"'
expect "hints: names it knows still work, others are left" 'grep -qE "^SECRET_KEY=.{20,}" "$APP/.env" && grep -q "^UNKNOWN=$" "$APP/.env"'

# By hand: a rollback always goes back to the version that ran before the update.
push good v2; run update site
expect "update: to the new version" '[[ $rc == 0 && "$(version)" == v2 ]]'
expect "update: cleans up after (old cache, images with no name)" 'grep -q "docker builder prune -af --filter until=168h" "$T/calls.log" && grep -qx "docker image prune -f" "$T/calls.log"'
expect "update: never prunes volumes" '! grep -qE "volume prune|--volumes" "$T/calls.log"'
push bad v3; run update site
expect "update to a broken version: fails, says how to go back" '[[ $rc != 0 ]] && grep -q "ops-app rollback site" "$T/out"'
expect "update to a broken version: no clean-up" '! grep -q "builder prune" "$T/calls.log"'
run rollback site
expect "rollback: back on v2" '[[ $rc == 0 && "$(version)" == v2 ]]'
push bad v4; run update site; run rollback site
expect "a second broken update: rollback goes to v2, not the broken v3" '[[ $rc == 0 && "$(version)" == v2 ]]'
push good v5
printf '#!/bin/sh\nexit 1\n' > "$T/bin/tar"; chmod +x "$T/bin/tar"
run update site
expect "backup fails: refuses, the code stays on v2" '[[ $rc != 0 && "$(version)" == v2 ]] && grep -q "nothing was updated" "$T/out"'
rm "$T/bin/tar"

# Automatic updates.
run auto --run
expect "auto: off by default" '[[ $rc == 0 && "$(version)" == v2 ]]'
run auto site on
expect "auto on: starts the timer" '[[ $rc == 0 ]] && grep -q "systemctl enable --now ops-app-auto.timer" "$T/calls.log"'
run auto --run
expect "auto: an app you rolled back stays there" '[[ $rc == 0 && "$(version)" == v2 ]] && grep -q "so it stays there" "$T/out"'
run update site
expect "update by hand: goes on to v5" '[[ $rc == 0 && "$(version)" == v5 ]]'
push good v6; run auto --run
expect "auto: takes the new version" '[[ $rc == 0 && "$(version)" == v6 ]]'
run auto --run
expect "auto: nothing new, nothing restarted" '[[ $rc == 0 ]] && ! grep -qE "compose (up|stop)" "$T/calls.log"'
push bad v7; run auto --run
expect "auto: a broken version goes back, and the job fails" '[[ $rc != 0 && "$(version)" == v6 ]] && grep -q "back on" "$T/out"'
run auto
expect "auto: the list says which version failed" 'grep -q "failed; waiting for a newer one" "$T/out"'
run auto --run
expect "auto: doesn't try the broken version again" '[[ $rc == 0 && "$(version)" == v6 ]] && ! grep -qE "compose (up|stop)" "$T/calls.log"'
push good v8; run auto --run
expect "auto: takes the fix" '[[ $rc == 0 && "$(version)" == v8 ]] && ! grep -q "^AUTO_FAILED=." "$T/apps/.meta/site.env"'
mv "$T/src" "$T/src-gone"; run auto --run
expect "auto: Git server away: no failure" '[[ $rc == 0 && "$(version)" == v8 ]] && grep -q "trying again next time" "$T/out"'
mv "$T/src-gone" "$T/src"
git -C "$T/src" commit -q --amend -m rewritten; push good v9; run auto --run
expect "auto: rewritten history: refuses, keeps v8" '[[ $rc != 0 && "$(version)" == v8 ]] && grep -q "stopped before changing anything" "$T/out"'
expect "auto: rewritten history: still on its branch" '[[ "$(git -C "$APP" rev-parse --abbrev-ref HEAD)" == main ]]'
run auto site off
expect "auto off for the last app: stops the timer" '[[ $rc == 0 ]] && grep -q "systemctl disable --now ops-app-auto.timer" "$T/calls.log"'
run auto
expect "auto off: not in the list" 'grep -q "None" "$T/out"'
run auto nosuch on
expect "auto on for an app not from Git: refuses" '[[ $rc != 0 ]]'

# What can be updated: looks only.
git -C "$APP" fetch -q; git -C "$APP" reset -q --hard origin/main; push good v10
run outdated site
expect "outdated: new commits, and the command" '[[ $rc == 0 ]] && grep -q "1 new commit" "$T/out" && grep -q "ops-app update site" "$T/out"'
expect "outdated: changes nothing" '[[ "$(version)" == v9 ]] && ! grep -qE "compose (up|stop|pull)|docker pull" "$T/calls.log"'
img() { mkdir -p "$T/apps/$1"; printf 'services:\n  a:\n    image: %s\n' "$2" > "$T/apps/$1/compose.yml"; printf '{"name":"%s","services":{"a":{"image":"%s"}}}\n' "$1" "$2" > "$T/apps/$1/image.json"; }
img media stale:1; run outdated media
expect "outdated: a newer image" 'grep -q "newer image.* of stale:1" "$T/out" && grep -q "ops-app pull media" "$T/out"'
img media fresh:1; run outdated media
expect "outdated: the same image: nothing to update" '[[ $rc == 0 ]] && grep -q "Nothing to update" "$T/out"'
img media off:1; run outdated media
expect "outdated: registry away: says so, not 'up to date'" 'grep -q "couldn.t ask the registry" "$T/out" && ! grep -qE "Up to date|Nothing to update" "$T/out"'
img media nextcloud:32-apache; run outdated media
expect "outdated: the next Nextcloud is out" 'grep -q "Nextcloud 33 is out" "$T/out" && ! grep -q "newer image" "$T/out"'
run outdated
expect "outdated: every app" 'grep -q "^site$" "$T/out" && grep -q "^media$" "$T/out"'
run outdated nosuch
expect "outdated: no such app: refuses" '[[ $rc != 0 ]]'
rm -r "$T/apps/media"

# One job at a time.
exec 8>>"$T/apps/.lock"; flock 8
OPS_APP_LOCK_WAIT=0 run backup site
expect "another job is running: waits, then says so" '[[ $rc != 0 ]] && grep -q "still running" "$T/out"'
exec 8>&-
run backup site
expect "the other job is done: goes ahead" '[[ $rc == 0 ]]'

# The audit's list of apps without a recent backup (lib/common.sh).
mkdir -p "$T/a/"{fresh,old,never,new,_proxy,notes} "$T/bk/"{fresh,old}
touch "$T/a/"{fresh,new,_proxy}/compose.yml "$T/bk/fresh/a.tar.gz"
touch -d '3 days ago' "$T/a/"{old,never}/compose.yml "$T/bk/old/a.tar.gz"
stale="$(. "$ROOT/lib/common.sh"; app_backups_stale "$T/a" "$T/bk")"
expect "audit: old and missing backups, not fresh ones, new apps or other folders" '[[ "$stale" == "never old" ]]'

echo
if (( FAILS )); then echo "$FAILS check(s) failed"; exit 1; fi
echo "All checks passed"
