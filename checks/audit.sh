#!/usr/bin/env bash
# Read-only security/health report. Changes nothing.
# Checks that can be fixed name a fix from checks/fix.sh.
#
#   sudo checks/audit.sh          human-readable report
#   sudo checks/audit.sh --json   one JSON object per line (used by the ops TUI)
#
# Exit code: 0 = no failures, 1 = at least one FAIL.
set -uo pipefail
# shellcheck source=../lib/common.sh
. "$(dirname "$0")/../lib/common.sh"
require_root; require_supported_os; load_config

JSON=0
[[ "${1:-}" == "--json" ]] && JSON=1

PASS=0; WARNS=0; FAILS=0
SECTION=""

json_str() {
  local s="$1"
  s="${s//\\/\\\\}"; s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"; s="${s//$'\t'/\\t}"; s="${s//$'\r'/}"
  printf '"%s"' "$s"
}

heading() {
  SECTION="$1"
  if (( JSON )); then printf '{"type":"section","title":%s}\n' "$(json_str "$1")"
  else printf '\n%s\n' "$1"; fi
}

# Informational line (no status).
detail() {
  if (( JSON )); then
    printf '{"type":"info","section":%s,"message":%s}\n' "$(json_str "$SECTION")" "$(json_str "$1")"
  else
    printf '  %s\n' "$1"
  fi
}

# check STATUS ID MESSAGE [FIX] [FIX_DESCRIPTION] [RISK]
#   STATUS: pass | warn | fail
#   FIX:    arguments for checks/fix.sh, e.g. "rpcbind" or "docker-allow 443/udp"
#   RISK:   safe (default) | caution (restarts SSH, opens a port, reboots...)
check() {
  local status="$1" id="$2" msg="$3" fix="${4:-}" desc="${5:-}" risk="${6:-safe}"
  case "$status" in
    pass) PASS=$((PASS + 1)); fix="" ;;
    warn) WARNS=$((WARNS + 1)) ;;
    fail) FAILS=$((FAILS + 1)) ;;
  esac
  if (( JSON )); then
    printf '{"type":"check","section":%s,"id":%s,"status":%s,"message":%s,"fix":%s,"fix_desc":%s,"risk":%s}\n' \
      "$(json_str "$SECTION")" "$(json_str "$id")" "$(json_str "$status")" "$(json_str "$msg")" \
      "$(json_str "$fix")" "$(json_str "$desc")" "$(json_str "$risk")"
    return
  fi
  local label color
  case "$status" in
    pass) label=PASS color="$C_GREEN" ;;
    warn) label=WARN color="$C_YELLOW" ;;
    fail) label=FAIL color="$C_RED" ;;
  esac
  printf '  %s%s%s %s\n' "$color" "$label" "$C_RESET" "$msg"
  if [[ -n "$fix" ]]; then
    printf '       fix: %s  ->  sudo %s/checks/fix.sh %s\n' "$desc" "$OPS_ROOT" "$fix"
  elif [[ -n "$desc" ]]; then
    printf '       how: %s\n' "$desc"
  fi
}

(( JSON )) || section "Audit: $(hostname) — $OS_ID $OS_VERSION — kernel $(uname -r)"

# --- System -----------------------------------------------------------------
heading "System"
detail "uptime: $(uptime -p)"
if [[ -f /var/run/reboot-required ]]; then
  check warn system.reboot "Reboot required to finish updates" \
    reboot "Reboot now (you'll be disconnected for about a minute)" caution
else
  check pass system.reboot "No reboot required"
fi

upgradable=$(apt-get -s -o Debug::NoLocking=1 upgrade 2>/dev/null | grep -c '^Inst' || true)
security=$(apt-get -s -o Debug::NoLocking=1 upgrade 2>/dev/null | grep '^Inst' | grep -ci security || true)
if (( security > 0 )); then
  check fail system.updates "$security pending security update(s) ($upgradable total)" updates "Install all pending updates"
elif (( upgradable > 0 )); then
  check warn system.updates "$upgradable pending update(s), none security" updates "Install all pending updates"
else
  check pass system.updates "All packages up to date"
fi

if [[ "$(apt-config dump APT::Periodic::Unattended-Upgrade 2>/dev/null)" == *'"1"'* ]]; then
  check pass system.auto-updates "Unattended upgrades enabled"
else
  check warn system.auto-updates "Unattended upgrades not enabled" auto-updates "Enable daily automatic security updates"
fi

if [[ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" == "yes" ]]; then
  check pass system.clock "Clock synchronized (timezone $(timedatectl show -p Timezone --value))"
else
  check warn system.clock "Clock not synchronized" ntp "Turn on network time sync"
fi

root_use=$(df --output=pcent / | tail -1 | tr -dc '0-9')
if (( root_use >= 90 )); then
  check fail system.disk "Root disk ${root_use}% full" disk "Free space: Docker cache and images with no name, apt cache, unused packages, journal (never volumes)"
elif (( root_use >= 80 )); then
  check warn system.disk "Root disk ${root_use}% full" disk "Free space: Docker cache and images with no name, apt cache, unused packages, journal (never volumes)"
else
  check pass system.disk "Root disk ${root_use}% used"
fi

detail "memory used: $(free -h | awk '/^Mem:/ {print $3"/"$2}'), swap: $(free -h | awk '/^Swap:/ {print $2}')"

# --- SSH --------------------------------------------------------------------
heading "SSH"
mkdir -p /run/sshd
sshd_conf="$(sshd -T 2>/dev/null)"
sshd_opt() { awk -v k="$1" '$1 == k { print $2; exit }' <<< "$sshd_conf"; }
SSH_FIX_DESC="Apply SSH hardening: keys only, no root login (refuses if you have no SSH key)"

if [[ "$(sshd_opt permitrootlogin)" == "no" ]]; then check pass ssh.root-login "Root login disabled"
else check fail ssh.root-login "Root login allowed (permitrootlogin $(sshd_opt permitrootlogin))" ssh-hardening "$SSH_FIX_DESC" caution; fi

if [[ "$(sshd_opt passwordauthentication)" == "no" ]]; then check pass ssh.password "Password login disabled"
else check fail ssh.password "Password login enabled" ssh-hardening "$SSH_FIX_DESC" caution; fi

if [[ "$(sshd_opt kbdinteractiveauthentication)" == "no" ]]; then check pass ssh.kbd "Keyboard-interactive login disabled"
else check warn ssh.kbd "Keyboard-interactive login enabled" ssh-hardening "$SSH_FIX_DESC" caution; fi

if [[ "$(sshd_opt x11forwarding)" == "no" ]]; then check pass ssh.x11 "X11 forwarding disabled"
else check warn ssh.x11 "X11 forwarding enabled" ssh-hardening "$SSH_FIX_DESC" caution; fi

detail "listening on port(s): $(current_ssh_ports | tr '\n' ' ')"

# --- Accounts ---------------------------------------------------------------
heading "Accounts"
uid0=$(awk -F: '$3 == 0 && $1 != "root" { printf "%s ", $1 }' /etc/passwd)
if [[ -z "$uid0" ]]; then check pass accounts.uid0 "Only root has UID 0"
else check fail accounts.uid0 "Other UID 0 accounts: ${uid0% }" "" \
  "Investigate first, this can mean a compromise. Then: sudo userdel <name>"; fi

empty=$(awk -F: '$2 == "" { printf "%s ", $1 }' /etc/shadow)
if [[ -z "$empty" ]]; then check pass accounts.empty-password "No accounts with empty passwords"
else check fail accounts.empty-password "Accounts with empty passwords: ${empty% }" \
  "lock-users ${empty% }" "Lock these accounts' passwords (SSH keys still work)" caution; fi

detail "users with a login shell: $(awk -F: '$7 !~ /(nologin|false|sync|halt|shutdown)$/ { printf "%s ", $1 }' /etc/passwd)"
detail "sudo group: $(getent group sudo | cut -d: -f4)"

# --- Firewall / intrusion prevention ----------------------------------------
heading "Firewall"
if command -v ufw >/dev/null && ufw status | grep -q 'Status: active'; then
  check pass firewall.ufw "UFW active"
  while IFS= read -r rule; do detail "  $rule"; done < <(ufw status | sed -n '/^--/,$p' | tail -n +2 | grep .)
else
  check fail firewall.ufw "UFW not active" firewall \
    "Enable UFW: deny inbound except SSH (current port kept open), HTTP and HTTPS" caution
fi

if systemctl is-active --quiet fail2ban 2>/dev/null; then
  banned=$(fail2ban-client status sshd 2>/dev/null | awk -F: '/Currently banned/ { gsub(/[[:space:]]/, "", $2); print $2 }')
  check pass firewall.fail2ban "fail2ban active (sshd currently banned: ${banned:-0})"
else
  check warn firewall.fail2ban "fail2ban not running" fail2ban "Install and start fail2ban for SSH"
fi

# --- Network exposure -------------------------------------------------------
heading "Network"
if ! command -v ss >/dev/null; then
  check warn network.ss "Can't inspect open ports: the 'ss' tool (iproute2) is missing" \
    install-iproute2 "Install iproute2 so the audit can check listening ports"
else
detail "listening ports (not localhost):"
# Skip the DHCP client (udp 68), which every cloud VM has.
while IFS= read -r line; do detail "  $line"; done < <(
  ss -tulnpH 2>/dev/null \
    | awk '$5 !~ /^(127\.|\[::1\]|::1)/ && !($1 == "udp" && $5 ~ /:68$/) { split($7, p, "\""); printf "%-4s %-28s %s\n", $1, $5, p[2] }' \
    | sort -u)

if ss -tulnH 2>/dev/null | awk '{print $5}' | grep -Eq '^(0\.0\.0\.0|\[::\]|\*):111$'; then
  check warn network.rpcbind "rpcbind listens on port 111 (only needed for NFS)" rpcbind "Stop and disable rpcbind"
else
  check pass network.rpcbind "rpcbind not exposed"
fi
fi

if command -v docker >/dev/null && systemctl is-active --quiet docker; then
  # Docker-published ports skip UFW. That's fine for ports UFW allows anyway
  # (e.g. 80/443 on a reverse proxy); flag only the others.
  ufw_allowed=" $(ufw status 2>/dev/null | awk '$2 ~ /^(ALLOW|LIMIT)$/ && $1 ~ /^[0-9]+(\/(tcp|udp))?$/ {printf "%s ", $1}') "
  expected=()
  flagged=0
  while IFS=$'\t' read -r cname ports; do
    # shellcheck disable=SC2013  # tokens like 443/udp never contain spaces
    for pp in $(grep -oE '(0\.0\.0\.0|\[::\]|::):[0-9-]+->[0-9-]+/(tcp|udp)' <<< "$ports" \
                | sed -E 's/^.*:([0-9-]+)->[0-9-]+\/(tcp|udp)$/\1\/\2/' | sort -u); do
      if [[ "$ufw_allowed" == *" $pp "* || "$ufw_allowed" == *" ${pp%/*} "* ]]; then
        expected+=("$pp")
      else
        flagged=1
        check warn "network.docker-port.$pp" "Container $cname publishes $pp to the internet, but UFW doesn't allow it (Docker bypasses UFW)" \
          "docker-allow $pp" "It's meant to be public: allow $pp in UFW so the firewall matches. (Not meant to be public? Publish it as 127.0.0.1:PORT instead.)" caution
      fi
    done
  done < <(docker ps --format '{{.Names}}\t{{.Ports}}' 2>/dev/null)

  if (( ! flagged )); then
    if [[ ${#expected[@]} -gt 0 ]]; then
      check pass network.docker "Docker publishes only ports UFW also allows: $(printf '%s\n' "${expected[@]}" | sort -u | tr '\n' ' ')"
    else
      check pass network.docker "No Docker containers publish ports to the internet"
    fi
  fi
fi

if command -v nginx >/dev/null; then
  if nginx -T 2>/dev/null | grep -qE '^\s*server_tokens\s+off'; then check pass network.nginx-tokens "nginx hides its version"
  else check warn network.nginx-tokens "nginx shows its version in responses" nginx-tokens "Set server_tokens off and reload nginx"; fi
fi

# --- Docker storage (only reports; cleaning is checks/clean.sh) -----------------
if command -v docker >/dev/null && systemctl is-active --quiet docker; then
  heading "Docker storage"
  daemon_json=/etc/docker/daemon.json
  # One setting from daemon.json: jq when it's there, else a plain search.
  djson() { # jq-path grep-key
    if command -v jq >/dev/null; then jq -r "$1 // empty" "$daemon_json" 2>/dev/null
    else grep -oE "\"$2\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" "$daemon_json" 2>/dev/null | head -1 | sed -E 's/.*"([^"]*)"$/\1/'; fi
  }
  limits_fix="Merge log limits and a build-cache cap into $daemon_json (keeps your other settings; restarts Docker, asking first if containers would stop)"

  log_driver="$(docker info -f '{{.LoggingDriver}}' 2>/dev/null)"
  if [[ "$log_driver" != json-file ]]; then
    check pass docker.logs "Container logs go to '$log_driver' (not json-file, which needs limits)"
  elif [[ -n "$(djson '.["log-opts"]["max-size"]' max-size)" ]]; then
    check pass docker.logs "Container logs are limited (max-size $(djson '.["log-opts"]["max-size"]' max-size))"
  else
    check warn docker.logs "Container logs have no size limit: each one grows forever" docker-limits "$limits_fix" caution
  fi

  cap="$(djson '.builder.gc.defaultMaxUsedSpace' defaultMaxUsedSpace)"
  if [[ -n "$cap" ]]; then
    check pass docker.build-cap "Build cache capped at $cap"
  elif [[ -n "$(djson '.builder.gc.policy | if . then "x" else empty end' policy)" ]]; then
    check pass docker.build-cap "Build cache has its own GC policy in $daemon_json"
  elif [[ -n "$(djson '.builder.gc.defaultKeepStorage' defaultKeepStorage)" ]]; then
    check warn docker.build-cap "Build cache: only defaultKeepStorage is set, which current Docker reads as a floor it keeps, not a cap" \
      docker-limits "$limits_fix" caution
  else
    check warn docker.build-cap "Build cache has no cap: it can grow until the disk is full" docker-limits "$limits_fix" caution
  fi

  # Over the cap by a clear margin (1.5x): the cap isn't working, or isn't loaded yet.
  cache="$(docker system df --format '{{.Type}}\t{{.Size}}' 2>/dev/null | awk -F'\t' '$1 == "Build Cache" { print $2 }')"
  limit="${cap:-${DOCKER_BUILD_CACHE_MAX:-10GB}}"
  cache_b="$(docker_bytes "${cache:-0B}")"; limit_b="$(docker_bytes "$limit")"
  if (( limit_b > 0 && cache_b * 2 > limit_b * 3 )); then
    check warn docker.build-cache "Build cache is ${cache}, well over its limit of $limit" disk \
      "Clean up: build cache unused for 7 days, images with no name, apt cache, journal (never volumes)"
  else
    check pass docker.build-cache "Build cache: ${cache:-0B} (limit $limit)"
  fi
  dangling="$(docker images -qf dangling=true 2>/dev/null | wc -l | tr -d ' ')"
  detail "images with no name (left over from updates): $dangling; clean with: sudo $OPS_ROOT/checks/clean.sh"
fi

# --- App proxy (Caddy in front of the Docker apps) ---------------------------------
if [[ -f /etc/ops-app.env ]] && command -v docker >/dev/null; then
  heading "App proxy"
  apps_dir="$(awk -F= '$1 == "APPS_DIR" { print $2 }' /etc/ops-app.env)"; apps_dir="${apps_dir:-$APPS_DIR}"
  proxy_dir="$apps_dir/_proxy"
  if [[ "$(docker inspect -f '{{.State.Running}}' caddy 2>/dev/null)" == true ]]; then
    check pass proxy.caddy "Caddy is running"
    if docker exec caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null 2>&1; then
      check pass proxy.config "Caddy's config is valid"
    else
      check fail proxy.config "Caddy's config is invalid: apps may not be reachable" "" \
        "See the error: docker exec caddy caddy validate --config /etc/caddy/Caddyfile. A broken app route? ops-app doctor names it."
    fi
  else
    check fail proxy.caddy "Caddy isn't running: no app is reachable by name" proxy-start "Start Caddy (docker compose up -d in $proxy_dir)"
  fi

  # Only Caddy should publish ports: anything else skips Caddy's allow-list and UFW.
  others="$(docker ps --format '{{.Names}}\t{{.Ports}}' 2>/dev/null |
    awk -F'\t' '$1 != "caddy" && $2 ~ /(0\.0\.0\.0|::|\[::\]):[0-9]+->/ { printf "%s ", $1 }')"
  if [[ -z "$others" ]]; then
    check pass proxy.ports "Only Caddy publishes ports"
  else
    check warn proxy.ports "Other containers publish ports, skipping Caddy: ${others% }" "" \
      "Remove their ports: lines and reach them through Caddy (ops-app adopt/route), or publish as 127.0.0.1:PORT"
  fi

  if grep -q 'local_certs' "$proxy_dir/conf/Caddyfile" 2>/dev/null; then
    live="$(docker exec caddy cat /data/caddy/pki/authorities/local/root.crt 2>/dev/null || true)"
    if [[ ! -s "$proxy_dir/public/root.crt" ]]; then
      check warn proxy.ca "The root certificate isn't exported: devices can't download it from http://ca.<domain>" \
        proxy-ca "Export Caddy's root certificate to the download page"
    elif [[ -n "$live" && "$live" != "$(cat "$proxy_dir/public/root.crt")" ]]; then
      check warn proxy.ca "The exported root certificate is out of date (Caddy made a new one)" \
        proxy-ca "Export Caddy's current root certificate to the download page"
    else
      check pass proxy.ca "Root certificate exported (http://ca.$(awk -F= '$1 == "APPS_DOMAIN" { print $2 }' /etc/ops-app.env))"
    fi
  fi
fi

# --- App backups (ops-app backup --all, nightly) -----------------------------------------
if [[ -f /etc/ops-app.env && -x /usr/local/bin/ops-app ]]; then
  heading "App backups"
  apps_dir="$(sed -n 's/^APPS_DIR=//p' /etc/ops-app.env)"; apps_dir="${apps_dir:-$APPS_DIR}"
  backup_dir="$(sed -n 's/^APPS_BACKUP_DIR=//p' /etc/ops-app.env)"; backup_dir="${backup_dir:-$APPS_BACKUP_DIR}"
  if ! systemctl is-enabled --quiet ops-app-backup.timer 2>/dev/null; then
    check warn backups.timer "Nightly app backups are off" "" "Set APPS_BACKUP=yes in this machine's settings and re-run the app-proxy module"
  else
    if [[ "$(systemctl show -p Result --value ops-app-backup.service 2>/dev/null)" == success ]]; then
      check pass backups.last "The last nightly backup run went fine"
    else
      check fail backups.last "The last nightly backup run failed" apps-backup \
        "Back up every app now (each stops for a moment). Why it failed: journalctl -u ops-app-backup -n 50" caution
    fi
    # Each app on its own: one can fail, or be left out, while the others are fine.
    stale=$(app_backups_stale "$apps_dir" "$backup_dir")
    if [[ -z "$stale" ]]; then
      check pass backups.age "Every app has a backup from the last 36 hours"
    else
      check fail backups.age "No backup from the last 36 hours: $stale" apps-backup \
        "Back up every app now (each stops for a moment)" caution
    fi
  fi
  # Automatic updates that failed: the app still runs, on its older version.
  failed_auto="$(grep -lE '^AUTO_FAILED=.' "$apps_dir"/.meta/*.env 2>/dev/null | xargs -r grep -lx 'AUTO=on' | sed 's|.*/||; s|\.env$||' | tr '\n' ' ' || true)"
  if [[ -n "$failed_auto" ]]; then
    check warn apps.auto "The newest version of these didn't work, so they stay on an older one: ${failed_auto% }" "" \
      "Push a fix (it's tried by itself), or see why: sudo ops-app update <name>"
  fi
fi

# --- AdGuard Home -------------------------------------------------------------
if [[ -x /opt/AdGuardHome/AdGuardHome ]]; then
  heading "AdGuard"
  if systemctl is-active --quiet AdGuardHome 2>/dev/null; then
    check pass adguard.service "AdGuard Home is running"
  else
    check fail adguard.service "AdGuard Home isn't running: devices using it get no DNS" adguard-start "Restart AdGuard Home"
  fi
  if ! command -v dig >/dev/null; then
    check warn adguard.dig "Can't test DNS answers: dig is missing" install-dns-tools "Install the DNS test tools (dig, rdisc6)"
  else
    if [[ -n "$(dig +short +time=2 +tries=1 debian.org A @127.0.0.1 2>/dev/null | grep -E '^[0-9.]+$' | head -1)" ]]; then
      check pass adguard.dns "Answers DNS on port 53"
    else
      check fail adguard.dns "Doesn't answer DNS on port 53 (asked for debian.org)" adguard-start \
        "Restart AdGuard Home (still failing? journalctl -u AdGuardHome -n 50)"
    fi
    # The names ops-scripts set (ADGUARD_REWRITES, recorded by the adguard module).
    if [[ -s /var/lib/ops-scripts/adguard-rewrites ]]; then
      wrong=""; n=0
      while IFS= read -r pair; do
        [[ "$pair" == *=* ]] || continue
        n=$((n + 1))
        name="${pair%%=*}"; want="${pair#*=}"; name="${name/\*/ops-audit}"
        got="$(dig +short +time=2 +tries=1 "$name" A @127.0.0.1 2>/dev/null | tr '\n' ' ')"
        [[ " $got" == *" $want "* ]] || wrong+="${pair%%=*} (wants $want, gets ${got:-nothing}) "
      done < /var/lib/ops-scripts/adguard-rewrites
      if [[ -z "$wrong" ]]; then
        check pass adguard.rewrites "Local names answer as set ($n rewrite(s))"
      else
        check fail adguard.rewrites "Local names answer wrongly: ${wrong% }" adguard-rewrites \
          "Put back the rewrites ops-scripts set (ADGUARD_REWRITES)"
      fi
    fi

    # The fixed IPv6 address (ADGUARD_IPV6), announced on the network by radvd.
    fixed6="$(cat /var/lib/ops-scripts/adguard-ipv6 2>/dev/null || true)"
    if [[ -n "$fixed6" ]]; then
      if ! ip -6 -o addr show 2>/dev/null | grep -q " $fixed6/64 "; then
        check fail adguard.fixed6 "The fixed IPv6 address $fixed6 isn't on this machine: devices told to use it get no answer" adguard-ipv6 \
          "Put the address back and restart radvd"
      elif ! systemctl is-active --quiet radvd; then
        check fail adguard.fixed6 "radvd isn't running: devices may not reach $fixed6" adguard-ipv6 "Put the address back and restart radvd"
      elif ! dig +time=2 +tries=1 +noall +comments ops-audit.invalid A @"$fixed6" 2>/dev/null | grep -q 'status:'; then
        check warn adguard.fixed6 "AdGuard doesn't answer on its fixed IPv6 address $fixed6" "" \
          "AdGuard → Settings → DNS settings: listen on all addresses (0.0.0.0), then re-check"
      else
        check pass adguard.fixed6 "Fixed IPv6 address $fixed6 is up and announced (radvd)"
      fi
    fi

    # The router also hands devices a DNS server over IPv6 (router advertisements), apart
    # from DHCP. If that one doesn't know the local names, they fail now and then.
    if ! command -v rdisc6 >/dev/null; then
      check warn adguard.ipv6 "Can't check the DNS server your router announces over IPv6: rdisc6 is missing" \
        install-dns-tools "Install the DNS test tools (dig, rdisc6)"
    else
      iface="$(ip -o route show default 2>/dev/null | awk '{ print $5; exit }')"
      # All answers, not just the first: with ADGUARD_IPV6 this machine announces too.
      ra="$(rdisc6 -r 2 -w 1500 "${iface:-eth0}" 2>/dev/null || true)"
      mapfile -t ra_dns < <(sed -n 's/^ *Recursive DNS server *: *//p' <<< "$ra" | sort -u)
      own6="$(ip -6 -o addr show scope global 2>/dev/null | awk '{ sub(/\/.*/, "", $4); print $4 }' | tr '\n' ' ')"
      # A name to ask: the first local name ops set, else just this machine's own address.
      probe=""; want=""
      if [[ -s /var/lib/ops-scripts/adguard-rewrites ]]; then
        probe="$(head -1 /var/lib/ops-scripts/adguard-rewrites)"; want="${probe#*=}"; probe="${probe%%=*}"; probe="${probe/\*/ops-audit}"
      fi
      if [[ -z "$ra" ]]; then
        detail "IPv6: no router advertisement heard (no IPv6 on this network?)"
      elif (( ${#ra_dns[@]} == 0 )); then
        check pass adguard.ipv6 "Your router announces no DNS server over IPv6 (devices use the DHCP one: this)"
      else
        bad6=""
        for s in "${ra_dns[@]}"; do
          [[ " $own6 " == *" $s "* ]] && continue
          if [[ -n "$probe" ]]; then
            got="$(dig +short +time=2 +tries=1 "$probe" A @"$s" 2>/dev/null | tr '\n' ' ')"
            [[ " $got" == *" $want "* ]] && continue   # e.g. a second AdGuard that copies this one
          fi
          bad6+="$s "
        done
        if [[ -z "$bad6" ]]; then
          check pass adguard.ipv6 "The DNS server your router announces over IPv6 knows the local names (${ra_dns[*]})"
        else
          check fail adguard.ipv6 "Your router announces another DNS server over IPv6 (${bad6% }): devices that ask it get 'doesn't exist' for local names, now and then" "" \
            "$(if [[ -n "$fixed6" ]]; then
                 echo "On the router's IPv6/LAN page, set the IPv6 DNS server to $fixed6 (fixed: ADGUARD_IPV6), or announce none"
               else
                 echo "Give this machine a fixed IPv6 address (ADGUARD_IPV6=auto in its settings, re-run the adguard module), then set the router's IPv6 DNS server to it (fd53::53), or announce none"
               fi)"
        fi
        detail "this machine's IPv6: ${own6:-none}"
      fi
    fi
  fi
  if [[ -f /etc/systemd/system/adguardhome-sync.service ]]; then
    if systemctl is-active --quiet adguardhome-sync; then
      check pass adguard.sync "Copies settings from the first AdGuard ($(awk -F'"' '/^  url:/ { print $2; exit }' /opt/adguardhome-sync/adguardhome-sync.yaml 2>/dev/null))"
    else
      check warn adguard.sync "Settings copying (adguardhome-sync) isn't running: this server drifts from the first one" \
        adguard-sync-start "Restart adguardhome-sync (still failing? journalctl -u adguardhome-sync -n 30)"
    fi
  fi
fi

# --- Encrypted copies elsewhere (restic) ---------------------------------------------
if [[ -r /etc/ops-restic/env ]]; then
  heading "Copies elsewhere (restic)"
  repo="$(sed -n 's/^RESTIC_REPOSITORY=//p' /etc/ops-restic/env)"
  last=/var/lib/ops-scripts/restic-last
  if [[ ! -r "$last" ]]; then
    check warn restic.last "No copy made yet to $repo" restic-backup "Make the first copy now (can take long)"
  else
    t="$(sed -n 's/^time=//p' "$last")"; st="$(sed -n 's/^status=//p' "$last")"; msg="$(sed -n 's/^message=//p' "$last")"
    age=$(( ($(date +%s) - ${t:-0}) / 3600 ))
    if [[ "$st" != ok ]]; then
      check fail restic.last "The last copy failed ${age}h ago: $msg" restic-backup "Try the copy again now (it prints why if it fails)"
    elif (( age > 36 )); then
      check fail restic.last "The last copy is ${age}h old (nightly copies stopped?)" restic-backup \
        "Make a copy now; then check the timer: systemctl list-timers ops-restic.timer"
    else
      check pass restic.last "Last copy ${age}h ago to $repo"
    fi
  fi
  if ! systemctl is-enabled --quiet ops-restic.timer 2>/dev/null; then
    check warn restic.timer "Nightly copies are off (ops-restic.timer isn't enabled)" "" "Re-run the restic module"
  fi
  # Copies nobody has restored from may not restore: a drill every few months.
  drill=/var/lib/ops-scripts/restic-restore-test
  if [[ -r "$last" ]]; then
    if [[ ! -r "$drill" ]]; then
      check warn restic.restore "No restore tried yet: the copies are untested" restic-test-restore \
        "Restore a folder from the newest copy into a temporary one, verify it, and time it"
    else
      t="$(sed -n 's/^time=//p' "$drill")"; st="$(sed -n 's/^status=//p' "$drill")"; msg="$(sed -n 's/^message=//p' "$drill")"
      days=$(( ($(date +%s) - ${t:-0}) / 86400 ))
      if [[ "$st" != ok ]]; then
        check fail restic.restore "The last restore drill failed ${days} day(s) ago: $msg" restic-test-restore "Try the restore drill again (it prints why if it fails)"
      elif (( days > 180 )); then
        check warn restic.restore "The last restore drill was ${days} days ago" restic-test-restore "Do it again (twice a year is enough)"
      else
        check pass restic.restore "Restore drill ${days} day(s) ago: $msg"
      fi
    fi
  fi
fi

# --- Tailscale --------------------------------------------------------------
if command -v tailscale >/dev/null; then
  heading "Tailscale"
  if tailscale_online; then
    ts_name=$(tailscale status --json 2>/dev/null | jq -r '.Self.DNSName // empty' 2>/dev/null | sed 's/\.$//')
    check pass tailscale.online "Connected: $(tailscale ip -4 2>/dev/null) ${ts_name}"
  else
    check warn tailscale.online "Installed but not connected" tailscale-up \
      "Log in: prints a URL, open it on your laptop and approve this server"
  fi
fi

# --- Tools ------------------------------------------------------------------
# Tools chosen in cli-tools / dev-tools, as recorded when they were installed,
# re-checked now. Dev tools are run as the login user, the way you'd use them.
if [[ -s "$TOOLS_STATE" ]]; then
  heading "Tools"
  cli_ok=0; cli_total=0
  live_log="$(mktemp)"
  while IFS=$'\t' read -r name kind status user detail hint _; do
    [[ -n "$name" ]] || continue
    out=""
    fix="tool $name"
    if [[ "$kind" == cli ]]; then
      cli_total=$((cli_total + 1))
      if pkg_installed "$name"; then cli_ok=$((cli_ok + 1)); continue; fi
      if [[ "$status" == skipped ]]; then
        check warn "tools.$name" "$name: $detail" "" "$hint"
        continue
      fi
    elif out="$(dev_tool_works "$name" "$user")"; then
      check pass "tools.$name" "$name works for $user ($out)"
      continue
    fi
    if [[ "$status" == failed ]]; then
      [[ "$hint" == "Install it again" ]] && hint=""
      check fail "tools.$name" "$name not installed: $detail" "$fix" "Install $name again${hint:+ ($hint)}"
    else
      # Was fine at install time but doesn't work now: explain what we see now.
      printf '%s\n' "${out:-}" > "$live_log"
      [[ "$kind" == cli ]] && echo "package $name is no longer installed" >> "$live_log"
      explain_failure "$live_log" "$name"
      [[ "$HINT" == "Install it again" ]] && HINT=""
      check fail "tools.$name" "$name stopped working: $REASON" "$fix" "Install $name again${HINT:+ ($HINT)}"
    fi
  done < "$TOOLS_STATE"
  rm -f "$live_log"
  (( cli_ok > 0 )) && check pass tools.cli "$cli_ok of $cli_total CLI tools installed"
fi

# --- EC2 --------------------------------------------------------------------
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 http://169.254.169.254/latest/meta-data/ 2>/dev/null || true)
if [[ "$code" == "401" ]]; then
  heading "EC2"; check pass ec2.imdsv2 "IMDSv2 enforced (metadata requires a token)"
elif [[ "$code" == "200" ]]; then
  heading "EC2"; check warn ec2.imdsv2 "IMDSv1 allowed" "" \
    "From your machine: aws ec2 modify-instance-metadata-options --instance-id <id> --http-tokens required"
fi

# --- Result -----------------------------------------------------------------
if (( JSON )); then
  printf '{"type":"summary","pass":%d,"warn":%d,"fail":%d}\n' "$PASS" "$WARNS" "$FAILS"
else
  echo
  printf '%sResult:%s %d pass, %d warn, %d fail\n' "$C_BOLD" "$C_RESET" "$PASS" "$WARNS" "$FAILS"
fi
(( FAILS == 0 ))
