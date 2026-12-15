#!/usr/bin/env bash
# AdGuard Home DNS: ad blocking + local names (run on its own LXC).
# Installs the latest release (checksum verified), sets it up without the web wizard,
# and adds ADGUARD_REWRITES, e.g. "*.home.internal=192.168.1.50" (the apps VM).
# Its own box on purpose: if the apps VM is down, your whole network still has DNS.
# With ADGUARD_SYNC_FROM it's a second DNS server that copies the first one's settings.
set -euo pipefail
# shellcheck source=../lib/common.sh
. "$(dirname "$0")/../lib/common.sh"
require_root; require_supported_os; load_config
ensure_packages curl jq ca-certificates bind9-dnsutils ndisc6   # dig, rdisc6: for checks/audit.sh

DIR=/opt/AdGuardHome
BIN="$DIR/AdGuardHome"
CREDS=/root/adguard-admin.txt   # kept: re-runs need it for the API (no tokens in AdGuard), and dns2 reads it
REWRITES_STATE=/var/lib/ops-scripts/adguard-rewrites   # what this module added (checks/audit.sh reads it)
SYNC_DIR=/opt/adguardhome-sync

# --- Install -------------------------------------------------------------------
if [[ ! -x "$BIN" ]]; then
  case "$(uname -m)" in
    x86_64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; armv7l) arch=armv7 ;;
    *) die "No AdGuard Home build for CPU $(uname -m)" ;;
  esac
  rel="$(gh_latest_release AdguardTeam/AdGuardHome)"
  tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
  gh_download_asset "$rel" "AdGuardHome_linux_${arch}.tar.gz" "$tmp/agh.tar.gz"
  tar -xzf "$tmp/agh.tar.gz" -C /opt
  "$BIN" -s install >/dev/null 2>&1 || die "AdGuard Home's service install failed"
  ok "AdGuard Home $(jq -r .tag_name <<< "$rel") installed in $DIR"
else
  ok "AdGuard Home already installed (it updates itself from its web UI)"
fi

# --- Free port 53: systemd-resolved's stub listener holds it on Ubuntu ------------
if command -v systemctl >/dev/null && systemctl is-active --quiet systemd-resolved && ss -lunpH 'sport = :53' | grep -q systemd-resolve; then
  write_if_changed /etc/systemd/resolved.conf.d/adguardhome.conf 0644 <<'EOF' || true
# Managed by ops-scripts (modules/87-adguard.sh): AdGuard Home serves port 53.
[Resolve]
DNS=127.0.0.1
DNSStubListener=no
EOF
  ln -sf /run/systemd/resolve/resolv.conf /etc/resolv.conf
  systemctl restart systemd-resolved
  info "Turned off systemd-resolved's stub on port 53"
fi

# --- Firewall: DNS from the LAN (web UI: HTTP 80 from the firewall module) ---------
if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q 'Status: active'; then
  ufw allow 53/udp comment 'DNS' >/dev/null
  ufw allow 53/tcp comment 'DNS' >/dev/null
  info "UFW: allowed DNS (53/udp, 53/tcp)"
fi

# --- First-time setup (what the :3000 web wizard would do) ----------------------
if [[ ! -s "$DIR/AdGuardHome.yaml" ]]; then
  if [[ -z "$ADGUARD_PASSWORD" ]]; then
    ADGUARD_PASSWORD="$(openssl rand -base64 18 | tr -d '/+=')"
    umask 077
    printf 'AdGuard Home web UI: http://%s/\nuser: %s\npassword: %s\n' \
      "$(hostname -I | awk '{print $1}')" "$ADGUARD_USER" "$ADGUARD_PASSWORD" > "$CREDS"
    info "Generated the admin password: saved to $CREDS"
  fi
  (( ${#ADGUARD_PASSWORD} >= 8 )) || die "ADGUARD_PASSWORD must be at least 8 characters"
  for _ in $(seq 1 20); do curl -fs -o /dev/null http://127.0.0.1:3000/ && break; sleep 1; done
  body="$(jq -n --arg u "$ADGUARD_USER" --arg p "$ADGUARD_PASSWORD" \
    '{web: {ip: "0.0.0.0", port: 80}, dns: {ip: "0.0.0.0", port: 53}, username: $u, password: $p}')"
  curl -fsS -X POST -H 'Content-Type: application/json' -d "$body" \
    http://127.0.0.1:3000/control/install/configure >/dev/null ||
    die "AdGuard's first-time setup failed. Finish it by hand at http://$(hostname -I | awk '{print $1}'):3000"
  ok "AdGuard Home set up: web UI on port 80, DNS on port 53"
  sleep 2
fi

# --- A fixed IPv6 address (ADGUARD_IPV6) ------------------------------------------------
# The router announces a DNS server over IPv6 too, apart from DHCP. AdGuard's own IPv6
# address carries the ISP's prefix, which changes, so pointing the router at it breaks
# later. A private address (ULA, e.g. fd53::53) never changes. Devices can only reach it
# if something announces its range as "on this network": radvd does that from here, as
# a router of nothing (lifetime 0: no default route through this machine), and also names
# this server as an IPv6 DNS server. AdGuard already listens on every address.
IPV6_UNIT=/etc/systemd/system/ops-dns-ipv6.service
RADVD_CONF=/etc/radvd.conf
IPV6_STATE=/var/lib/ops-scripts/adguard-ipv6   # the address set (checks/audit.sh reads it)
ip6="$(adguard_ipv6)" || die "ADGUARD_IPV6='$ADGUARD_IPV6' isn't a private IPv6 address (fc00::/7, e.g. fd53::53), auto or off"
if [[ -n "$ip6" ]]; then
  prefix6="$(adguard_ipv6_prefix "$ip6")"
  iface="$(ip -o route show default 2>/dev/null | awk '{ print $5; exit }')"; iface="${iface:-eth0}"
  ipbin="$(command -v ip)"
  ip6_changed=0
  write_if_changed "$IPV6_UNIT" 0644 <<EOF && ip6_changed=1 || true
# Managed by ops-scripts (modules/87-adguard.sh): AdGuard's fixed IPv6 address (ADGUARD_IPV6).
[Unit]
Description=Fixed IPv6 address $ip6 for the DNS server
After=network-online.target
Wants=network-online.target
Before=radvd.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$ipbin -6 addr replace $ip6/64 dev $iface preferred_lft forever
ExecStop=-$ipbin -6 addr del $ip6/64 dev $iface

[Install]
WantedBy=multi-user.target
EOF
  write_if_changed "$RADVD_CONF" 0644 <<EOF && ip6_changed=1 || true
# Managed by ops-scripts (modules/87-adguard.sh): announces $prefix6 as on this network,
# so devices can reach the DNS server at $ip6. Not a router: AdvDefaultLifetime 0.
interface $iface {
  AdvSendAdvert on;
  AdvDefaultLifetime 0;
  MinRtrAdvInterval 30;
  MaxRtrAdvInterval 120;
  prefix $prefix6 {
    AdvOnLink on;
    AdvAutonomous on;
  };
  RDNSS $ip6 {
  };
};
EOF
  ensure_packages radvd   # after its config: its service starts on install
  systemctl daemon-reload
  systemctl enable ops-dns-ipv6 radvd >/dev/null 2>&1
  # The address set last time, if ADGUARD_IPV6 changed since: take it off.
  prev="$(cat "$IPV6_STATE" 2>/dev/null || true)"
  [[ -n "$prev" && "$prev" != "$ip6" ]] && ip -6 addr del "$prev/64" dev "$iface" 2>/dev/null || true
  if (( ip6_changed )); then systemctl restart ops-dns-ipv6 radvd; else systemctl start ops-dns-ipv6 radvd; fi
  mkdir -p "$(dirname "$IPV6_STATE")"; echo "$ip6" > "$IPV6_STATE"
  if systemctl is-active --quiet radvd && ip -6 -o addr show dev "$iface" | grep -q " $ip6/64 "; then
    ok "Fixed IPv6 address $ip6 (announced on the network as $prefix6)"
  else
    warn "The fixed IPv6 address $ip6 isn't up (see: systemctl status ops-dns-ipv6 radvd)"
  fi
elif [[ -f "$IPV6_UNIT" ]]; then
  systemctl disable --now ops-dns-ipv6 >/dev/null 2>&1 || true
  rm -f "$IPV6_UNIT"; systemctl daemon-reload
  if grep -q '^# Managed by ops-scripts' "$RADVD_CONF" 2>/dev/null; then
    systemctl disable --now radvd >/dev/null 2>&1 || true
    rm -f "$RADVD_CONF"
  fi
  prev="$(cat "$IPV6_STATE" 2>/dev/null || true)"
  [[ -n "$prev" ]] && ip -6 addr del "$prev/64" dev "$(ip -o route show default | awk '{ print $5; exit }')" 2>/dev/null || true
  rm -f "$IPV6_STATE"
  ok "No fixed IPv6 address any more (ADGUARD_IPV6 is off). Set the router's IPv6 DNS back first, if it pointed here."
fi

# --- API calls need the login -------------------------------------------------
if [[ -z "$ADGUARD_PASSWORD" && -r "$CREDS" ]]; then
  ADGUARD_PASSWORD="$(awk '/^password:/ { print $2 }' "$CREDS")"
fi
if [[ -z "$ADGUARD_PASSWORD" ]]; then
  [[ -z "$ADGUARD_REWRITES$ADGUARD_UPSTREAMS" ]] ||
    warn "Set ADGUARD_PASSWORD to let this module manage rewrites/upstreams; add them in the web UI meanwhile."
  exit 0
fi
api() { # method path [json]
  curl -fsS -u "$ADGUARD_USER:$ADGUARD_PASSWORD" -X "$1" -H 'Content-Type: application/json' \
    ${3:+-d "$3"} "http://127.0.0.1/control/$2"
}
for _ in $(seq 1 20); do api GET status >/dev/null 2>&1 && break; sleep 1; done
api GET status >/dev/null || die "Can't log in to AdGuard's API (wrong ADGUARD_USER/ADGUARD_PASSWORD?)"

# --- Local names --------------------------------------------------------------------
# Adds ADGUARD_REWRITES, and takes away rewrites this module added before that are no
# longer listed (it never touches ones you made in the web UI). ADGUARD_DROP, set by
# proxmox/new-machine.sh when a machine is removed, takes away exact name=ip pairs.
have="$(api GET rewrite/list)"
has_rewrite() { jq -e --arg d "$1" --arg a "$2" 'any(.[]; .domain == $d and .answer == $a)' <<< "$have" >/dev/null; }
for pair in $ADGUARD_REWRITES; do
  [[ "$pair" == *=* ]] || die "ADGUARD_REWRITES entry '$pair' must look like name=ip"
done
gone=" ${ADGUARD_DROP:-} "
if [[ -f "$REWRITES_STATE" ]]; then
  while IFS= read -r pair; do gone+="$pair "; done < "$REWRITES_STATE"
fi
for pair in $gone; do
  [[ "$pair" == *=* && " $ADGUARD_REWRITES " != *" $pair "* ]] || continue
  d="${pair%%=*}" a="${pair#*=}"
  if has_rewrite "$d" "$a"; then
    api POST rewrite/delete "$(jq -nc --arg d "$d" --arg a "$a" '{domain: $d, answer: $a}')" >/dev/null
    ok "Rewrite $d -> $a (removed: no longer listed)"
  fi
done
for pair in $ADGUARD_REWRITES; do
  d="${pair%%=*}" a="${pair#*=}"
  if has_rewrite "$d" "$a"; then
    ok "Rewrite $d -> $a"
    continue
  fi
  # Same name pointing elsewhere: replace it.
  jq -c --arg d "$d" '.[] | select(.domain == $d)' <<< "$have" | while read -r old; do
    api POST rewrite/delete "$old" >/dev/null
  done
  api POST rewrite/add "$(jq -nc --arg d "$d" --arg a "$a" '{domain: $d, answer: $a}')" >/dev/null
  ok "Rewrite $d -> $a (added)"
done
mkdir -p "$(dirname "$REWRITES_STATE")"
for pair in $ADGUARD_REWRITES; do echo "$pair"; done > "$REWRITES_STATE"

# --- Upstreams ------------------------------------------------------------------
if [[ -n "$ADGUARD_UPSTREAMS" ]]; then
  # shellcheck disable=SC2086
  api POST dns_config "$(jq -nc --args '{upstream_dns: $ARGS.positional}' $ADGUARD_UPSTREAMS)" >/dev/null
  ok "Upstream DNS: $ADGUARD_UPSTREAMS"
fi

# --- Second DNS server: copy the first one's settings -------------------------------
# adguardhome-sync, every 10 minutes: filters, rewrites, upstreams, clients and so on,
# from ADGUARD_SYNC_FROM to this one. Logins and DHCP are not copied.
rc=0
sync_from="$ADGUARD_SYNC_FROM"; [[ "$sync_from" == off ]] && sync_from=""
if [[ -n "$sync_from" ]]; then
  origin="$sync_from"; [[ "$origin" == http*://* ]] || origin="http://$origin"
  # The first server's password: given now, kept from last time, or this one's own.
  sync_pw="$ADGUARD_SYNC_PASSWORD"
  if [[ -z "$sync_pw" && -r "$SYNC_DIR/origin.env" ]]; then
    sync_pw="$(awk -F= '$1 == "ORIGIN_PASSWORD" { sub(/^[^=]*=/, ""); print }' "$SYNC_DIR/origin.env")"
  fi
  [[ -n "$sync_pw" ]] || sync_pw="$ADGUARD_PASSWORD"
  if ! curl -fsS -o /dev/null --max-time 5 -u "$ADGUARD_SYNC_USER:$sync_pw" "$origin/control/status" 2>/dev/null; then
    warn "Can't log in to the first AdGuard at $origin, so this one doesn't copy its settings yet."
    hint "Put its web UI password in ADGUARD_SYNC_PASSWORD in /opt/ops-scripts/clients/$(hostname -s).env, then: sudo /opt/ops-scripts/bootstrap.sh -c /opt/ops-scripts/clients/$(hostname -s).env --only adguard"
    rc=3
  else
    if [[ ! -x "$SYNC_DIR/adguardhome-sync" ]]; then
      case "$(uname -m)" in
        x86_64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; armv7l) arch=armv7 ;;
        *) die "No adguardhome-sync build for CPU $(uname -m)" ;;
      esac
      rel="$(gh_latest_release bakito/adguardhome-sync)"
      ver="$(jq -r .tag_name <<< "$rel")"
      stmp="$(mktemp -d)"
      gh_download_asset "$rel" "adguardhome-sync_${ver#v}_linux_${arch}.tar.gz" "$stmp/sync.tar.gz"
      tar -xzf "$stmp/sync.tar.gz" -C "$stmp"
      install -d -m 700 "$SYNC_DIR"
      install -m 0755 "$stmp/adguardhome-sync" "$SYNC_DIR/adguardhome-sync"
      rm -rf "$stmp"
      ok "adguardhome-sync $ver installed"
    fi
    install -d -m 700 "$SYNC_DIR"
    yq() { jq -Rn --arg v "$1" '$v'; }   # a JSON string is a valid YAML string
    # The origin's password is kept on its own, so later re-runs don't need it again.
    printf 'ORIGIN_PASSWORD=%s\n' "$sync_pw" | write_if_changed "$SYNC_DIR/origin.env" 0600 || true
    sync_changed=0
    write_if_changed "$SYNC_DIR/adguardhome-sync.yaml" 0600 <<EOF && sync_changed=1 || true
# Managed by ops-scripts (modules/87-adguard.sh): copies $origin's settings here.
cron: "*/10 * * * *"
runOnStart: true
continueOnError: true
origin:
  url: $(yq "$origin")
  username: $(yq "$ADGUARD_SYNC_USER")
  password: $(yq "$sync_pw")
replica:
  url: "http://127.0.0.1"
  username: $(yq "$ADGUARD_USER")
  password: $(yq "$ADGUARD_PASSWORD")
api:
  port: 0
features:
  dhcp:
    serverConfig: false
    staticLeases: false
  theme: false
  tlsConfig: false
EOF
    write_if_changed /etc/systemd/system/adguardhome-sync.service 0644 <<EOF && sync_changed=1 || true
# Managed by ops-scripts (modules/87-adguard.sh)
[Unit]
Description=Copy AdGuard Home settings from $origin
After=network-online.target AdGuardHome.service
Wants=network-online.target

[Service]
ExecStart=$SYNC_DIR/adguardhome-sync --config $SYNC_DIR/adguardhome-sync.yaml run
Restart=on-failure
RestartSec=30

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable adguardhome-sync >/dev/null 2>&1
    if (( sync_changed )) || ! systemctl is-active --quiet adguardhome-sync; then systemctl restart adguardhome-sync; fi
    ok "Copies the settings of $origin every 10 minutes (log: journalctl -u adguardhome-sync)"
  fi
elif [[ "$ADGUARD_SYNC_FROM" == off && -f /etc/systemd/system/adguardhome-sync.service ]]; then
  systemctl disable --now adguardhome-sync >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/adguardhome-sync.service
  systemctl daemon-reload
  ok "No longer copies settings from another AdGuard (ADGUARD_SYNC_FROM=off)"
fi

ip="$(hostname -I | awk '{print $1}')"
ok "DNS server: $ip   web UI: http://$ip/"
if [[ -n "$sync_from" ]]; then
  info "Router: add $ip as the SECOND DHCP DNS server, after ${sync_from#*://}, so devices fall back to it."
else
  info "Router: set the DHCP DNS server to $ip, so every device uses it."
fi
if [[ -n "$ip6" ]]; then
  info "Router, IPv6 page: set the IPv6 DNS server to $ip6 (or announce none). It never changes."
fi
first="${ADGUARD_REWRITES%% *}"; first="${first%%=*}"
[[ -n "$first" ]] && info "Test from any machine:  dig +short ${first/\*/test} @$ip"
exit "$rc"
