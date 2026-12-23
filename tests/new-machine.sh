#!/usr/bin/env bash
# shellcheck disable=SC2016  # stand-ins and checks are code in single quotes, run later
# Runs proxmox/new-machine.sh against stand-ins for Proxmox's commands (pct, pvesh,
# pveam...), so creating, listing and removing machines can be checked anywhere,
# including CI. Nothing outside a temporary folder is touched.
#
#   tests/new-machine.sh          (exit code 0 = all passed)
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NM="$ROOT/proxmox/new-machine.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/state" "$T/lxc" "$T/cache"
touch "$T/guests" "$T/exec.log" "$T/calls.log"

# --- Stand-ins ------------------------------------------------------------------------
mock() { printf '#!/usr/bin/env bash\nT=%q\n%s\n' "$T" "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }

mock id 'if [ "${1:-}" = -u ]; then echo 0; else exec /usr/bin/env -S id "$@"; fi'
mock dpkg 'echo amd64'
mock ping 'exit 1'   # nothing answers ping
# One device ignores ping but answers ARP; another left only a failed entry.
mock ip 'case "$*" in
  "neigh show to 192.0.2.77") echo "192.0.2.77 dev vmbr0 lladdr 02:00:00:00:00:77 REACHABLE" ;;
  "neigh show to 192.0.2.5") echo "192.0.2.5 dev vmbr0 FAILED" ;;
esac; exit 0'
mock pveam 'case "$1" in
  available) echo "system          debian-13-standard_13.1-2_amd64.tar.zst" ;;
  list) echo "local:vztmpl/debian-13-standard_13.1-2_amd64.tar.zst" ;;
esac; exit 0'
mock pvesh 'path="$2"
[[ "$1" == get ]] || { echo "pvesh $*" >> "$T/calls.log"; exit 0; }
case "$path" in
  /cluster/backup) if [ -e "$T/backup-all" ]; then echo "[{\"id\":\"b1\",\"all\":1,\"schedule\":\"02:00\",\"storage\":\"hdd\"}]"; else echo "[]"; fi ;;
  */firewall/rules) echo "[{\"pos\":0,\"comment\":\"ops-scripts: SSH\"},{\"pos\":1,\"comment\":\"mine\"},{\"pos\":2,\"comment\":\"ops-scripts: ping\"}]" ;;
  /cluster/firewall/options) echo "{\"enable\":0}" ;;
  /cluster/resources)
    printf "["; sep=""
    while read -r id name; do [ -n "$id" ] || continue; printf "%s{\"vmid\":%s,\"name\":\"%s\"}" "$sep" "$id" "$name"; sep=","; done < "$T/guests"
    echo "]" ;;
  /cluster/nextid) echo "\"300\"" ;;
  */network/vmbr0) echo "{\"iface\":\"vmbr0\",\"cidr\":\"192.0.2.10/24\",\"gateway\":\"192.0.2.1\"}" ;;
  */network) echo "[{\"iface\":\"vmbr0\",\"cidr\":\"192.0.2.10/24\",\"gateway\":\"192.0.2.1\"}]" ;;
  */storage)
    if [[ " $* " == *" vztmpl "* ]]; then echo "[{\"storage\":\"local\"}]"
    elif [[ " $* " == *" backup "* ]]; then echo "[{\"storage\":\"local\",\"avail\":9},{\"storage\":\"hdd\",\"avail\":5}]"
    else echo "[{\"storage\":\"local-lvm\",\"avail\":100000000000}]"; fi ;;
  *) echo "[]" ;;
esac'
mock qm 'echo "qm $*" >> "$T/calls.log"
case "$1" in status) grep -q "^$2 " "$T/guests" && echo "status: running" ;; esac
exit 0'
mock pct 'echo "pct $*" >> "$T/calls.log"
case "$1" in
  create) echo "$2 $(sed -n "s/.*--hostname \([^ ]*\).*/\1/p" <<< "$*")" >> "$T/guests"
          printf "arch: amd64\nhostname: x\n" > "$T/lxc/$2.conf" ;;
  status) grep -q "^$2 " "$T/guests" && echo "status: running" ;;
  destroy) sed -i "/^$2 /d" "$T/guests" ;;
  exec) shift 3; printf "%s\n---\n" "$*" >> "$T/exec.log"
        if [[ "$*" == *firewall_ports* ]]; then printf "tcp 22 - SSH\ntcp 80 - HTTP\nboth 53 - DNS\n"; fi ;;
esac
exit 0'

export PATH="$T/bin:$PATH" OPS_PVE_STATE="$T/state" OPS_PVE_LXC_CONF="$T/lxc" OPS_PVE_CACHE="$T/cache"
ssh-keygen -q -t ed25519 -N '' -C test@laptop -f "$T/key"
KEY="$(cat "$T/key.pub")"

# --- Checks ---------------------------------------------------------------------------
FAILS=0
pass() { printf '  ok    %s\n' "$1"; }
bad()  { printf '  FAIL  %s\n' "$1"; FAILS=$((FAILS + 1)); }
expect() { if eval "$2"; then pass "$1"; else bad "$1"; fi; }   # name, test
run() { "$NM" "$@" > "$T/out" 2>&1; }                           # output in $T/out
new() { # recipe name id ip [extra...]
  local r="$1" n="$2" i="$3" ip="$4"; shift 4
  run --recipe "$r" --name "$n" --id "$i" --ip "$ip" --gateway 192.0.2.1 --user omar --ssh-key "$KEY" "$@"
}
show_out() { sed 's/^/        | /' "$T/out" | tail -15; }

echo "new-machine.sh against stand-ins in $T"

# An apps VM that exists already (made earlier), so new AdGuard machines get its name.
cat > "$T/state/150.env" <<'CONF'
ENABLE_DOCKER=yes
ENABLE_APP_PROXY=yes
APPS_DOMAIN=home.internal
ADMIN_USER='omar'
PVE_ID=150
PVE_NAME=apps
PVE_RECIPE=apps
PVE_KIND=vm
PVE_IP=192.0.2.50/24
PVE_DONE=yes
CONF
echo "150 apps" >> "$T/guests"

new dns dns 200 192.0.2.2/24; rc=$?
expect "create dns: finishes" '[[ $rc == 0 ]]'; [[ $rc == 0 ]] || show_out
expect "create dns: marked done" 'grep -q "^PVE_DONE=yes" "$T/state/200.env"'
expect "create dns: gets the apps VM name" 'grep -q "ADGUARD_REWRITES=.\*\.home\.internal=192\.0\.2\.50" "$T/state/200.env"'
expect "create dns: not a copy" '! grep -q "^ADGUARD_SYNC_FROM" "$T/state/200.env"'

new dns dns2 201 192.0.2.3/24; rc=$?
expect "create dns2: finishes" '[[ $rc == 0 ]]'; [[ $rc == 0 ]] || show_out
expect "create dns2: copies dns" 'grep -q "^ADGUARD_SYNC_FROM=.192\.0\.2\.2." "$T/state/201.env"'
expect "create dns2: reads the first one's password" 'grep -q "adguard-admin.txt" "$T/exec.log"'

new lxc box 202 192.0.2.4/24 --set ENABLE_TAILSCALE=yes; rc=$?
expect "create LXC with Tailscale: finishes" '[[ $rc == 0 ]]'; [[ $rc == 0 ]] || show_out
expect "create LXC with Tailscale: /dev/net/tun passed in" 'grep -q "^lxc.mount.entry: /dev/net/tun" "$T/lxc/202.conf"'

expect "firewall: turned on with DROP for the LXC" 'grep -q "pvesh set /nodes/.*/lxc/202/firewall/options --enable 1 --policy_in DROP" "$T/calls.log"'
expect "firewall: DNS opened for tcp and udp" 'grep -q "lxc/202/firewall/rules .*--proto udp --dport 53" "$T/calls.log" && grep -q "lxc/202/firewall/rules .*--proto tcp --dport 53" "$T/calls.log"'
expect "firewall: old ops rules replaced, yours kept" 'grep -q "pvesh delete .*/lxc/202/firewall/rules/2" "$T/calls.log" && grep -q "pvesh delete .*/lxc/202/firewall/rules/0" "$T/calls.log" && ! grep -q "lxc/202/firewall/rules/1" "$T/calls.log"'
expect "firewall: warns the datacenter firewall is off" 'grep -q "off for the whole datacenter" "$T/out"'

expect "no backup job: says so after creating" 'grep -q "No nightly Proxmox backup includes" "$T/out"'

new lxc plain 203 192.0.2.5/24; rc=$?
expect "create plain LXC: no /dev/net/tun" '! grep -q "dev/net/tun" "$T/lxc/203.conf"'

new dns dns 204 192.0.2.6/24; rc=$?
expect "name already used: refused" '[[ $rc != 0 ]] && grep -q "already exists" "$T/out"'

new lxc quiet 205 192.0.2.77/24; rc=$?
expect "address of a device that ignores ping: refused" '[[ $rc != 0 ]] && grep -q "02:00:00:00:00:77" "$T/out"'

run --info; rc=$?
expect "--info: valid JSON" '[[ $rc == 0 ]] && jq -e . "$T/out" >/dev/null'
expect "--info: 5 machines" '[[ "$(jq ".machines | length" "$T/out")" == 5 ]]'
expect "--info: sync_from for dns2" '[[ "$(jq -r ".machines[] | select(.name == \"dns2\") | .sync_from" "$T/out")" == 192.0.2.2 ]]'

sed -i '/^150 /d' "$T/guests"   # the apps VM is deleted in Proxmox
run --info
expect "--info: deleted machine listed as gone" '[[ "$(jq -r ".gone[0].name" "$T/out")" == apps ]]'
run --list
expect "--list: says deleted" 'grep -q "apps .*deleted" "$T/out"'

: > "$T/exec.log"
run --remove 150; rc=$?
expect "remove deleted apps VM: finishes" '[[ $rc == 0 ]]'; [[ $rc == 0 ]] || show_out
expect "remove: settings forgotten" '[[ ! -f "$T/state/150.env" ]]'
expect "remove: name gone from dns settings" '! grep -q "home.internal=192.0.2.50" "$T/state/200.env"'
expect "remove: AdGuard told to drop it" 'grep -q "ADGUARD_DROP=" "$T/exec.log"'

run --remove 200; rc=$?
expect "remove existing without --destroy: refused" '[[ $rc != 0 ]] && [[ -f "$T/state/200.env" ]]'
run --remove 200 --destroy; rc=$?
expect "remove --destroy: finishes" '[[ $rc == 0 ]]'; [[ $rc == 0 ]] || show_out
expect "remove --destroy: destroyed in Proxmox" 'grep -q "pct destroy 200" "$T/calls.log"'
expect "remove --destroy: warns that dns2 copied it" 'grep -q "dns2 copied its settings" "$T/out"'

run --backup-job; rc=$?
expect "--backup-job: creates one on the backup disk, not local" '[[ $rc == 0 ]] && grep -q "pvesh create /cluster/backup --id ops-nightly .*--storage hdd --all 1" "$T/calls.log"'
touch "$T/backup-all"; : > "$T/calls.log"
run --backup-job; rc=$?
expect "--backup-job: leaves an existing all-machines job alone" '[[ $rc == 0 ]] && grep -q "already backs up every machine: b1" "$T/out" && ! grep -q "create /cluster/backup" "$T/calls.log"'

echo
if (( FAILS )); then echo "$FAILS check(s) failed"; exit 1; fi
echo "All checks passed"
