#!/usr/bin/env bash
# Tailscale VPN: reach this server privately from your devices.
# Optional: Tailscale SSH, and closing public SSH so it's only reachable over Tailscale.
set -euo pipefail
# shellcheck source=../lib/common.sh
. "$(dirname "$0")/../lib/common.sh"
require_root; require_supported_os; load_config

# In an LXC, Tailscale needs the host's /dev/net/tun passed in (Proxmox: two lines in
# /etc/pve/lxc/<id>.conf, which proxmox/new-machine.sh adds when the recipe uses Tailscale).
if in_container && [[ ! -c /dev/net/tun ]]; then
  die_fix "This container has no /dev/net/tun, which Tailscale needs" \
    "On the Proxmox host: ops → Machines → this one → Update (or: proxmox/new-machine.sh --refresh <ID>) adds it and restarts the container. Made it yourself? Add to /etc/pve/lxc/<ID>.conf:  lxc.cgroup2.devices.allow: c 10:200 rwm  and  lxc.mount.entry: /dev/net/tun dev/net/tun none bind,create=file  then: pct reboot <ID>"
fi

if ! command -v tailscale >/dev/null; then
  ensure_packages ca-certificates curl
  curl -fsSL "https://pkgs.tailscale.com/stable/$OS_ID/$OS_CODENAME.noarmor.gpg" \
    -o /usr/share/keyrings/tailscale-archive-keyring.gpg
  curl -fsSL "https://pkgs.tailscale.com/stable/$OS_ID/$OS_CODENAME.tailscale-keyring.list" \
    -o /etc/apt/sources.list.d/tailscale.list
  apt_get update
  apt_install tailscale
  ok "Tailscale installed"
else
  ok "Tailscale already installed ($(tailscale version | head -1))"
fi
systemctl enable --now tailscaled >/dev/null 2>&1

# Tailscale's recommended UFW rule: trust traffic arriving over the tailnet.
# 41641/udp lets devices connect directly instead of through a relay.
if ufw status 2>/dev/null | grep -q 'Status: active'; then
  ufw allow in on tailscale0 comment 'Tailscale' >/dev/null
  ufw allow 41641/udp comment 'Tailscale direct connections' >/dev/null
  info "UFW: allowed traffic on tailscale0 and 41641/udp"
fi

ssh_flag=false
is_true "$TAILSCALE_SSH" && ssh_flag=true
flags=(--ssh="$ssh_flag")
[[ -n "$TAILSCALE_HOSTNAME" ]] && flags+=(--hostname="$TAILSCALE_HOSTNAME")

# Subnet router: lets tailnet devices reach LAN addresses through this machine
# (e.g. the apps VM and the AdGuard box, so https://<app>.home.internal works anywhere).
routes="$(tr ' ' '\n' <<< "${TAILSCALE_ADVERTISE_ROUTES:-}" | grep -v '^$' | paste -sd, - || true)"
flags+=(--advertise-routes="$routes")
if [[ -n "$routes" ]]; then
  write_if_changed /etc/sysctl.d/99-tailscale.conf 0644 <<'EOF' && sysctl -q -p /etc/sysctl.d/99-tailscale.conf || true
# Managed by ops-scripts (modules/65-tailscale.sh): forwarding for the subnet router
net.ipv4.ip_forward = 1
net.ipv6.conf.all.forwarding = 1
EOF
  if ufw status 2>/dev/null | grep -q 'Status: active'; then
    ufw route allow in on tailscale0 comment 'Tailscale subnet routes' >/dev/null
  fi
  info "Advertising routes: $routes"
fi

if tailscale_online; then
  tailscale set "${flags[@]}"
  ok "Already connected; applied settings (Tailscale SSH: $ssh_flag)"
elif [[ -n "$TAILSCALE_AUTHKEY" ]]; then
  up=("${flags[@]}" --auth-key="$TAILSCALE_AUTHKEY" --timeout=90s)
  [[ -n "$TAILSCALE_TAGS" ]] && up+=(--advertise-tags="$TAILSCALE_TAGS")
  info "Connecting to your tailnet"
  tailscale up "${up[@]}" || die "tailscale up failed. Is the auth key valid and unused (or reusable)?"
  ok "Connected to your tailnet"
else
  warn "Not logged in to Tailscale yet. Run this and open the URL it prints:"
  warn "  sudo tailscale up$($ssh_flag && echo ' --ssh')${TAILSCALE_HOSTNAME:+ --hostname=$TAILSCALE_HOSTNAME}${routes:+ --advertise-routes=$routes}"
  exit 0
fi

name="$(tailscale status --json 2>/dev/null | jq -r '.Self.DNSName // empty' 2>/dev/null | sed 's/\.$//' || true)"

# --- The admin console steps, through Tailscale's API ---
# Either an OAuth client (doesn't expire; TAILSCALE_OAUTH_CLIENT_ID + _SECRET) or an API key
# (TAILSCALE_API_KEY, expires in 1-90 days). Secrets go to curl through stdin/a pipe, never
# its command line, so they don't show up in ps.
ts_auth=""
ts_how="give a Tailscale OAuth client or API key"
ts_api() { # method path [json]
  curl -fsS --max-time 20 -K <(printf 'header = "Authorization: Bearer %s"\n' "$ts_auth") \
    -X "$1" ${3:+-H 'Content-Type: application/json' -d "$3"} "https://api.tailscale.com/api/v2/$2"
}
split=()
for pair in $TAILSCALE_SPLIT_DNS; do
  [[ "$pair" == *=* ]] || die_fix "TAILSCALE_SPLIT_DNS entry '$pair' must look like domain=server" "e.g. TAILSCALE_SPLIT_DNS=\"home.internal=192.168.1.2\""
  split+=("$pair")
done
if [[ -n "$TAILSCALE_OAUTH_CLIENT_SECRET" ]]; then
  ensure_packages jq
  [[ -n "$TAILSCALE_OAUTH_CLIENT_ID" ]] || die_fix "TAILSCALE_OAUTH_CLIENT_SECRET is set but TAILSCALE_OAUTH_CLIENT_ID isn't" \
    "Copy the client ID shown next to the secret (admin console → Settings → OAuth clients) into TAILSCALE_OAUTH_CLIENT_ID"
  # An access token lasts an hour, plenty for the steps below.
  ts_auth="$(printf 'client_id=%s&client_secret=%s' "$TAILSCALE_OAUTH_CLIENT_ID" "$TAILSCALE_OAUTH_CLIENT_SECRET" \
    | curl -fsS --max-time 20 --data-binary @- https://api.tailscale.com/api/v2/oauth/token 2>/dev/null \
    | jq -r '.access_token // empty' 2>/dev/null || true)"
  if [[ -z "$ts_auth" ]]; then
    warn "Tailscale didn't accept the OAuth client (wrong ID or secret, or the client was deleted?)"
    hint "Check both in admin console → Settings → OAuth clients (make a new one if the secret is lost). Meanwhile do the steps by hand: they're printed below."
  fi
elif [[ -n "$TAILSCALE_API_KEY" ]]; then
  ts_auth="$TAILSCALE_API_KEY"
fi
if [[ -n "$ts_auth" ]]; then
  ensure_packages jq
  node="$(tailscale status --json | jq -r '.Self.ID // empty')"
  # A server shouldn't drop off the tailnet when its login expires (180 days).
  if ts_api POST "device/$node/key" '{"keyExpiryDisabled": true}' >/dev/null; then
    ok "Key expiry disabled for this server"
  else
    warn "Couldn't turn off key expiry through Tailscale's API (API key expired or not an admin's, or the OAuth client lacks Devices → Core write?)"
    hint "Disable it by hand: admin console → Machines → ${name:-this machine} → Disable key expiry. For next time an OAuth client doesn't expire: see docs/tailscale.md."
  fi
  if [[ -n "$routes" ]]; then
    if ts_api POST "device/$node/routes" "$(jq -nc --arg r "$routes" '{routes: ($r | split(","))}')" >/dev/null; then
      ok "Routes approved: $routes"
    else
      warn "Couldn't approve the routes through the API (OAuth client needs Devices → Routes write)"
      hint "Approve them by hand: admin console → Machines → ${name:-this machine} → Edit route settings"
    fi
  fi
  if (( ${#split[@]} )); then
    body="$(printf '%s\n' "${split[@]}" | jq -Rnc '[inputs | split("=") | {(.[0]): (.[1] | split(","))}] | add')"
    if ts_api PATCH "tailnet/-/dns/split-dns" "$body" >/dev/null; then
      ok "Split DNS: $TAILSCALE_SPLIT_DNS (tailnet devices ask that server for those names)"
    else
      warn "Couldn't set split DNS through the API (OAuth client needs DNS write)"
      hint "Set it by hand: admin console → DNS → Nameservers → Add → Custom, restrict to the domain"
    fi
  fi
else
  info "Once, for a server: admin console → Machines → ${name:-this machine} → Disable key expiry (or $ts_how)"
  if [[ -n "$routes" ]]; then
    info "Approve the routes once: admin console → Machines → ${name:-this machine} → Edit route settings (or $ts_how)"
  fi
  for pair in "${split[@]}"; do
    info "Split DNS, once: admin console → DNS → Add nameserver ${pair#*=}, restricted to ${pair%%=*} (or $ts_how)"
  done
fi
ok "Tailscale IP: $(tailscale ip -4)${name:+  name: $name}"
info "From any device on your tailnet:  ssh $ADMIN_USER@${name:-$(tailscale ip -4)}"

# Close public SSH now that Tailscale works. The firewall module does the actual
# rule changes, so re-running bootstrap keeps it consistent.
if is_true "$TAILSCALE_SSH_ONLY"; then
  bash "$OPS_ROOT/modules/30-firewall.sh"
fi
