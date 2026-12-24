#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # checks are code in single quotes, run later (they use rc)
# Runs 'ops-app new' with the neko-brave template against stand-ins for docker and ip.
# Checks a template's question (ASK): the answer from the ops UI goes into .env as it is
# ($ and # included), empty works, a ' is refused before anything is made, and with no
# one to ask the random password stays. Also: {{VM_IP}} is the address traffic leaves
# from, and 'ops-app up' puts it right in .env when the VM's address changed.
# Nothing outside a temp folder.
#
#   tests/ops-app-template.sh     (exit code 0 = all passed)
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/apps" "$T/backups" "$T/data"
cat > "$T/bin/docker" <<'EOF'
#!/usr/bin/env bash
echo "docker $*" >> "$T/calls.log"
case "$1" in inspect) echo false ;; esac
exit 0
EOF
# The VM: its LAN address is $VM_IP; docker0 comes first in the list on purpose.
cat > "$T/bin/ip" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  *"route get"*) echo "1.1.1.1 via 192.168.1.1 dev ens18 src $VM_IP uid 0" ;;
  *addr*) printf '3: docker0    inet 172.17.0.1/16 scope global docker0\n2: ens18    inet %s/24 scope global ens18\n' "$VM_IP" ;;
esac
EOF
chmod +x "$T/bin/docker" "$T/bin/ip"
cat > "$T/conf" <<CONF
APPS_DIR=$T/apps
APPS_DOMAIN=home.internal
PROXY_SUBNET=172.30.0.0/16
TEMPLATES_DIR=$ROOT/apps/templates
APPS_BACKUP_DIR=$T/backups
APPS_DATA_DIR=$T/data
CONF
export PATH="$T/bin:$PATH" T OPS_APP_CONF="$T/conf" OPS_APP_TEST=1 OPS_APP_NO_UI=1 VM_IP=192.168.1.50

FAILS=0
expect() { if eval "$2"; then printf '  ok    %s\n' "$1"; else printf '  FAIL  %s\n' "$1"; FAILS=$((FAILS + 1)); fi; }
run() { : > "$T/calls.log"; "$ROOT/apps/ops-app" "$@" > "$T/out" 2>&1 < /dev/null; rc=$?; }
envv() { sed -n "s/^$2=//p" "$T/apps/$1/.env"; }

echo "ops-app new --template neko-brave against stand-ins in $T"

# shellcheck disable=SC2016
OPS_APP_ANSWER='tv pa$$ #1' run new brave --template neko-brave
expect "answer from the ops UI: made" '[[ $rc == 0 ]]'
expect "answer: in .env as it is, single-quoted" '[[ "$(envv brave NEKO_PASSWORD)" == "'"'"'tv pa\$\$ #1'"'"'" ]]'
expect "answer: only once in .env" '[[ $(grep -c "^NEKO_PASSWORD=" "$T/apps/brave/.env") == 1 ]]'
expect ".env is private" '[[ "$(stat -c %a "$T/apps/brave/.env")" == 600 ]]'
expect "{{VM_IP}}: the LAN address, not docker0's" '[[ "$(envv brave NEKO_LAN_IP)" == 192.168.1.50 ]]'
expect "no placeholder left" '! grep -q "{{" "$T/apps/brave/.env" "$T/apps/brave/compose.yml"'
expect "the password isn't printed" '! grep -q "pa\\$\\$" "$T/out"'

OPS_APP_ANSWER='' run new open --template neko-brave
expect "empty answer (no password): made" '[[ $rc == 0 && "$(envv open NEKO_PASSWORD)" == "'"''"'" ]]'

OPS_APP_ANSWER="it's" run new bad --template neko-brave
expect "answer with ': refused" '[[ $rc != 0 ]] && grep -q "single quote" "$T/out"'
expect "answer with ': nothing made" '[[ ! -e "$T/apps/bad" ]]'

run new quiet --template neko-brave
expect "no one to ask: a random password stays" '[[ $rc == 0 && "$(envv quiet NEKO_PASSWORD)" =~ ^[A-Za-z0-9]{32}$ ]]'

VM_IP=192.168.1.77 run up brave
expect "up, VM's address changed: put right in .env" '[[ $rc == 0 && "$(envv brave NEKO_LAN_IP)" == "'"'"'192.168.1.77'"'"'" ]]'
expect "up, VM's address changed: says so" 'grep -q "NEKO_LAN_IP" "$T/out"'
expect "up, VM's address changed: the password is kept" '[[ "$(envv brave NEKO_PASSWORD)" == "'"'"'tv pa\$\$ #1'"'"'" ]]'
VM_IP=192.168.1.77 run up brave
expect "up, address right: .env left alone" '! grep -q "NEKO_LAN_IP" "$T/out"'

echo
if (( FAILS )); then echo "$FAILS check(s) failed"; exit 1; fi
echo "All checks passed"
