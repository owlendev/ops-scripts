#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # checks are code in single quotes, run later (they use rc)
# Runs 'ops-app upgrade' on a Nextcloud app with a stand-in for docker. The stand-in
# "runs" whatever major version compose.yml names, has images up to $NC_NEWEST, and
# turns an app off at 34. Checks: one major version per step, a backup before each,
# --to stops early, nothing happens without --yes. Also: restoring a backup on a machine
# without the app names the command to make it again. Nothing outside a temp folder.
#
#   tests/ops-app-upgrade.sh     (exit code 0 = all passed)
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/apps/cloud" "$T/backups" "$T/tpl"
cat > "$T/bin/docker" <<'EOF'
#!/usr/bin/env bash
echo "docker $*" >> "$T/calls.log"
tag() { grep -oE 'nextcloud:[^"[:space:]]+' compose.yml | head -1 | sed 's/nextcloud://'; }
case "$1" in
  info) exit 0 ;;
  inspect) echo false; exit 0 ;;
  volume) exit 0 ;;
  pull) sleep 1  # backups are named by the second: real steps take minutes
        m="${2#nextcloud:}"; m="${m%%-*}"
        if (( m <= NC_NEWEST )); then echo "pulled"; else echo "manifest unknown" >&2; exit 1; fi ;;
  compose) shift
    case "$1" in
      config) printf '{"name":"cloud","services":{"app":{"image":"nextcloud:%s"},"cron":{"image":"nextcloud:%s","entrypoint":["/cron.sh"]},"db":{"image":"postgres:17"}}}\n' "$(tag)" "$(tag)" ;;
      exec) shift; while [[ "$1" == -* ]]; do [[ "$1" == -u ]] && shift; shift; done
            shift 3  # app php occ
            m="$(tag)"; m="${m%%-*}"; m="${m%%.*}"
            case "$1" in
              status) printf '{"installed":true,"versionstring":"%s.0.4","maintenance":false,"needsDbUpgrade":false}\n' "$m" ;;
              app:list) if (( m >= 34 )); then echo '{"enabled":{},"disabled":{"oldapp":"1.0"}}'; else echo '{"enabled":{},"disabled":{}}'; fi ;;
            esac ;;
      ps) [[ " $* " == *" -q "* ]] && echo abc ;;
    esac ;;
esac
exit 0
EOF
chmod +x "$T/bin/docker"
cat > "$T/conf" <<CONF
APPS_DIR=$T/apps
APPS_DOMAIN=home.internal
TEMPLATES_DIR=$T/tpl
APPS_BACKUP_DIR=$T/backups
APPS_BACKUP_KEEP=10
CONF
export PATH="$T/bin:$PATH" T OPS_APP_CONF="$T/conf" OPS_APP_TEST=1 OPS_APP_NO_UI=1 OPS_APP_UPGRADE_WAIT=10
app() { printf 'services:\n  app:\n    image: nextcloud:%s\n' "$1" > "$T/apps/cloud/compose.yml"; }

FAILS=0
expect() { if eval "$2"; then printf '  ok    %s\n' "$1"; else printf '  FAIL  %s\n' "$1"; FAILS=$((FAILS + 1)); fi; }
run() { : > "$T/calls.log"; "$ROOT/apps/ops-app" "$@" > "$T/out" 2>&1; rc=$?; }

echo "ops-app upgrade against a stand-in docker in $T"
app 32-apache
run upgrade cloud
expect "without --yes: refuses" '[[ $rc != 0 ]] && grep -q "Run it again with --yes" "$T/out"'
expect "without --yes: compose.yml unchanged" 'grep -q "nextcloud:32-apache" "$T/apps/cloud/compose.yml"'

NC_NEWEST=34 run upgrade cloud --yes
expect "to the newest: finishes" '[[ $rc == 0 ]]' || sed 's/^/        | /' "$T/out"
expect "to the newest: one major at a time" '[[ "$(grep -o "docker pull nextcloud:[0-9]*-apache" "$T/calls.log" | tr "\n" " ")" == "docker pull nextcloud:33-apache docker pull nextcloud:34-apache docker pull nextcloud:35-apache " ]]'
expect "to the newest: compose.yml on 34, suffix kept" 'grep -q "image: nextcloud:34-apache$" "$T/apps/cloud/compose.yml"'
expect "to the newest: a backup before each step" '[[ $(ls "$T/backups/cloud" | wc -l) == 2 ]]'
expect "to the newest: says 34 is the newest" 'grep -q "34 is the newest" "$T/out"'
expect "to the newest: names the app it turned off" 'grep -q "Turned off.*oldapp" "$T/out"'
expect "backup holds the compose.yml from before" 'tar -xzOf "$(ls -1tr "$T/backups/cloud"/*.tar.gz | head -1)" ./files.tar | tar -xO ./compose.yml | grep -q "nextcloud:32-apache"'

rm -rf "$T/backups/cloud"; app 32.0.3-apache
NC_NEWEST=40 run upgrade cloud --to 33 --yes
expect "--to 33 from a full version tag: finishes" '[[ $rc == 0 ]]' || sed 's/^/        | /' "$T/out"
expect "--to 33: stops there" 'grep -q "image: nextcloud:33-apache$" "$T/apps/cloud/compose.yml" && ! grep -q "pull nextcloud:34" "$T/calls.log"'

NC_NEWEST=40 run upgrade cloud --to 33 --yes
expect "--to the version it's on: nothing to do" '[[ $rc == 0 ]] && grep -q "already on Nextcloud 33" "$T/out" && ! grep -q "docker pull" "$T/calls.log"'

app latest
NC_NEWEST=40 run upgrade cloud --yes
expect "a moving tag (latest): refuses" '[[ $rc != 0 ]] && grep -q "not pinned to a major version" "$T/out"'

printf 'services:\n  web:\n    image: nginx:1\n' > "$T/apps/cloud/compose.yml"
NC_NEWEST=40 run upgrade cloud --yes
expect "not Nextcloud: refuses" '[[ $rc != 0 ]] && grep -q "doesn.t run Nextcloud" "$T/out"'

# Restoring on a new machine, where the app doesn't exist yet: says how to make it again.
mkdir -p "$T/apps/.meta"; echo FROM_TEMPLATE=nextcloud > "$T/apps/.meta/cloud.env"
rm -rf "$T/backups/cloud"; app 33-apache
run backup cloud
bk="$(ls -1 "$T/backups/cloud"/*.tar.gz 2>/dev/null | head -1)"
expect "backup records the template it came from" 'tar -xzOf "$bk" ./backup.txt | grep -q "^template=nextcloud$"'
mv "$T/apps/cloud" "$T/cloud-gone"
run restore cloud "$bk" --yes
expect "restore with no such app here: refuses, names the command to make it" '[[ $rc != 0 ]] && grep -q "ops-app new cloud --template nextcloud" "$T/out"'
expect "restore with no such app here: changes nothing" '[[ ! -e "$T/apps/cloud" && $(ls "$T/backups/cloud" | wc -l) == 1 ]]'
mv "$T/cloud-gone" "$T/apps/cloud"

echo
if (( FAILS )); then echo "$FAILS check(s) failed"; exit 1; fi
echo "All checks passed"
