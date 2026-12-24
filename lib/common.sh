#!/usr/bin/env bash
# Shared helpers for bootstrap.sh, modules/*, checks/* and tools/*.
# Keep this file bash-3.2 compatible: tools/ may run on macOS.

[[ -n "${OPS_COMMON_LOADED:-}" ]] && return 0
OPS_COMMON_LOADED=1

OPS_ROOT="${OPS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
export OPS_ROOT

# Never let apt/dpkg/needrestart stop and ask questions.
export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a
export NEEDRESTART_SUSPEND=1

if [[ -t 1 ]]; then
  C_RESET=$'\033[0m'; C_RED=$'\033[31m'; C_GREEN=$'\033[32m'
  C_YELLOW=$'\033[33m'; C_BLUE=$'\033[34m'; C_BOLD=$'\033[1m'
else
  C_RESET=''; C_RED=''; C_GREEN=''; C_YELLOW=''; C_BLUE=''; C_BOLD=''
fi

_ts()    { date '+%H:%M:%S'; }
info()   { printf '%s[%s]%s %s\n' "$C_BLUE" "$(_ts)" "$C_RESET" "$*"; }
ok()     { printf '%s[%s] OK%s   %s\n' "$C_GREEN" "$(_ts)" "$C_RESET" "$*"; }
warn()   { printf '%s[%s] WARN%s %s\n' "$C_YELLOW" "$(_ts)" "$C_RESET" "$*" >&2; }
die()    { printf '%s[%s] FAIL%s %s\n' "$C_RED" "$(_ts)" "$C_RESET" "$*" >&2; exit 1; }
err()    { printf '%s[%s] FAIL%s %s\n' "$C_RED" "$(_ts)" "$C_RESET" "$*" >&2; }  # like die, but carries on
section() { printf '\n%s==> %s%s\n' "$C_BOLD" "$*" "$C_RESET"; }

is_true() {
  case "${1:-}" in
    1|y|Y|yes|Yes|YES|true|True|TRUE|on|On|ON) return 0 ;;
    *) return 1 ;;
  esac
}

require_root() {
  [[ "$(id -u)" -eq 0 ]] || die "This must run as root (use sudo)."
}

require_supported_os() {
  [[ -r /etc/os-release ]] || die "Cannot detect OS (/etc/os-release missing)."
  # shellcheck disable=SC1091
  . /etc/os-release
  case "${ID:-}" in
    ubuntu|debian) ;;
    *) die "Unsupported OS '${ID:-unknown}'. Only Ubuntu and Debian are supported." ;;
  esac
  export OS_ID="$ID" OS_CODENAME="${VERSION_CODENAME:-}" OS_VERSION="${VERSION_ID:-}"
}

# Loads config/default.env, then the file in $OPS_CONFIG (if set).
# Precedence: config file > environment variables > defaults.
load_config() {
  [[ -n "${OPS_CONFIG_LOADED:-}" ]] && return 0
  set -a
  # shellcheck source=../config/default.env
  . "$OPS_ROOT/config/default.env"
  if [[ -n "${OPS_CONFIG:-}" ]]; then
    [[ -f "$OPS_CONFIG" ]] || die "Config file not found: $OPS_CONFIG"
    # shellcheck disable=SC1090
    . "$OPS_CONFIG"
  fi
  set +a
  export OPS_CONFIG_LOADED=1
}

# apt-get wrapper: waits for the dpkg lock (cloud-init / unattended-upgrades
# often hold it on first boot) and keeps existing config files on upgrade.
apt_get() {
  apt-get -y -q \
    -o DPkg::Lock::Timeout=600 \
    -o Dpkg::Options::=--force-confdef \
    -o Dpkg::Options::=--force-confold \
    "$@"
}

apt_install() { apt_get install "$@"; }

pkg_installed() {
  dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q "install ok installed"
}

# True if apt can install the package on this OS version.
apt_available() {
  apt-cache policy "$1" 2>/dev/null | awk '/Candidate:/ { print $2 }' | grep -qv '^(none)$'
}

# Install whichever of the given packages are missing.
ensure_packages() {
  local p missing=()
  for p in "$@"; do pkg_installed "$p" || missing+=("$p"); done
  [[ ${#missing[@]} -eq 0 ]] && return 0
  apt_get update
  apt_install "${missing[@]}"
}

# Debian/Ubuntu rename some binaries to avoid clashes; add the usual names.
link_distro_names() {
  [[ -x /usr/bin/fdfind && ! -e /usr/local/bin/fd ]]  && ln -s /usr/bin/fdfind /usr/local/bin/fd
  [[ -x /usr/bin/batcat && ! -e /usr/local/bin/bat ]] && ln -s /usr/bin/batcat /usr/local/bin/bat
  return 0
}

# Latest release of a GitHub repo (owner/name) as JSON.
# Set GITHUB_TOKEN if you hit the API rate limit (60 requests/hour per IP).
gh_latest_release() {
  local auth=() out code
  [[ -n "${GITHUB_TOKEN:-}" ]] && auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
  if ! out="$(curl -sSL ${auth[@]+"${auth[@]}"} -w '\n%{http_code}' \
                "https://api.github.com/repos/$1/releases/latest" 2>&1)"; then
    die "Cannot reach api.github.com for $1: $(tail -1 <<< "$out")"
  fi
  code="${out##*$'\n'}"
  case "$code" in
    200)     printf '%s\n' "${out%$'\n'*}" ;;
    403|429) die "GitHub API rate limit reached for $1 (60 requests/hour per IP without GITHUB_TOKEN)" ;;
    404)     die "No releases found for $1" ;;
    *)       die "GitHub API returned HTTP $code for $1" ;;
  esac
}

# Download one asset of a release and verify its SHA-256 checksum.
gh_download_asset() { # release_json asset_name dest
  local url digest
  url=$(jq -r --arg n "$2" '.assets[] | select(.name == $n) | .browser_download_url' <<< "$1")
  [[ -n "$url" ]] || die "Release asset '$2' not found"
  digest=$(jq -r --arg n "$2" '.assets[] | select(.name == $n) | .digest // empty' <<< "$1")
  curl -fsSL "$url" -o "$3" || die "Download of $2 failed (network problem?)"
  if [[ "$digest" == sha256:* ]]; then
    echo "${digest#sha256:}  $3" | sha256sum -c --quiet - || die "Checksum mismatch for $2"
  else
    warn "No checksum published for $2; not verified"
  fi
}

# --- App proxy -------------------------------------------------------------------
# Copy Caddy's root certificate (PROXY_TLS=internal) to the http://ca.<domain> page.
# Waits up to WAIT seconds for Caddy to make it; returns 1 if it doesn't exist yet.
proxy_export_ca() { # proxy_dir domain [wait]
  local crt="" fp _
  for _ in $(seq 1 "${3:-1}"); do
    crt="$(docker exec caddy cat /data/caddy/pki/authorities/local/root.crt 2>/dev/null || true)"
    [[ -n "$crt" ]] && break
    sleep 1
  done
  [[ -n "$crt" ]] || return 1
  printf '%s\n' "$crt" | write_if_changed "$1/public/root.crt" 0644 || true
  fp="$(openssl x509 -in "$1/public/root.crt" -noout -fingerprint -sha256 | cut -d= -f2)"
  sed -e "s|__DOMAIN__|$2|g" -e "s|__FP__|$fp|g" "$OPS_ROOT/apps/proxy/index.html" |
    write_if_changed "$1/public/index.html" 0644 || true
}

# app_backups_stale APPS_DIR BACKUP_DIR: the apps with no backup from the last 36 hours,
# space separated. An app made less than 36 hours ago may not have one yet.
app_backups_stale() {
  local d n f out=""
  for d in "$1"/*/; do
    d="${d%/}"; n="${d##*/}"
    [[ "$n" == [_.]* ]] && continue
    for f in compose.yml compose.yaml docker-compose.yml docker-compose.yaml; do
      [[ -f "$d/$f" ]] || continue
      if [[ -z "$(find "$2/$n" -name '*.tar.gz' -mmin -2160 2>/dev/null | head -1)" ]] &&
         { [[ -d "$2/$n" ]] || [[ -n "$(find "$d/$f" -mmin +2160)" ]]; }; then out+="$n "; fi
      break
    done
  done
  printf '%s' "${out% }"
}

# --- AdGuard's fixed IPv6 address (ADGUARD_IPV6) ---------------------------------------
# adguard_ipv6: the address to use, or nothing (off). Needs load_config first.
# adguard_ipv6_prefix ADDR: its /64, e.g. fd53::/64. Both fail on an address that
# isn't private (fc00::/7): an ISP address would change, which is what this avoids.
adguard_ipv6() {
  local a="${ADGUARD_IPV6:-}"
  case "${a,,}" in
    ""|off|no|none) return 0 ;;
    auto) if [[ -n "${ADGUARD_SYNC_FROM:-}" && "${ADGUARD_SYNC_FROM:-}" != off ]]; then a=fd53::54; else a=fd53::53; fi ;;
  esac
  a="${a%/64}"
  adguard_ipv6_prefix "$a" >/dev/null || return 1
  echo "${a,,}"
}
adguard_ipv6_prefix() {
  local a="${1,,}" head tail g out=() n i
  [[ "$a" =~ ^f[cd][0-9a-f]{0,2}: && "$a" =~ ^[0-9a-f:]+$ ]] || return 1
  if [[ "$a" == *::* ]]; then
    [[ "${a#*::}" != *::* ]] || return 1
    head="${a%%::*}"; tail="${a#*::}"
  else
    head="$a"; tail=""
  fi
  local -a v6h=() v6t=()
  [[ -n "$head" ]] && IFS=: read -ra v6h <<< "$head"
  [[ -n "$tail" ]] && IFS=: read -ra v6t <<< "$tail"
  n=$(( 8 - ${#v6h[@]} - ${#v6t[@]} ))
  if [[ "$a" == *::* ]]; then (( n >= 1 )) || return 1; else (( n == 0 )) || return 1; fi
  out=("${v6h[@]}"); for (( i = 0; i < n; i++ )); do out+=(0); done; out+=("${v6t[@]}")
  for g in "${out[@]}"; do [[ "$g" =~ ^[0-9a-f]{1,4}$ ]] || return 1; done
  # The first four groups, written short (leading zeros dropped; trailing zero groups as ::).
  local p=""
  for (( i = 0; i < 4; i++ )); do p+="$(printf '%x' "$((16#${out[i]}))"):"; done
  p="${p%:}"; while [[ "$p" == *:0 ]]; do p="${p%:0}"; done
  echo "$p::/64"
}

# --- Firewall rules for outside the machine ----------------------------------------
# What this machine's settings open, one "proto port [source] [comment]" per line
# (proto tcp, udp or both). proxmox/new-machine.sh turns it into Proxmox firewall
# rules for containers, where UFW may not run. Keep it in step with the modules that
# open ports (firewall, adguard, tailscale). Needs load_config first.
firewall_ports() {
  local r
  printf 'tcp %s %s SSH\n' "$SSH_PORT" "${SSH_ALLOW_FROM:--}"
  is_true "$FIREWALL_ALLOW_HTTP" && echo "tcp 80 - HTTP"
  is_true "$FIREWALL_ALLOW_HTTPS" && echo "tcp 443 - HTTPS"
  is_true "${ENABLE_ADGUARD:-no}" && { echo "both 53 - DNS"; echo "tcp 80 - AdGuard web UI"; }
  is_true "${ENABLE_TAILSCALE:-no}" && echo "udp 41641 - Tailscale direct connections"
  for r in $FIREWALL_EXTRA_PORTS; do
    case "$r" in
      */tcp|*/udp) printf '%s %s - extra\n' "${r##*/}" "${r%/*}" ;;
      *) printf 'both %s - extra\n' "$r" ;;
    esac
  done
  return 0
}

# --- Tool results --------------------------------------------------------------
# cli-tools and dev-tools record each tool's result here; checks/audit.sh re-checks
# them and checks/fix.sh reinstalls them. Columns (tab separated):
#   name  kind(cli|dev)  status(ok|failed|skipped)  user  detail(version or reason)  hint  time
TOOLS_STATE=/var/lib/ops-scripts/tools.tsv

_one_line() { tr '\t\n' '  ' <<< "$1" | sed 's/  *$//'; }

tool_record() { # name kind status user detail hint
  local f
  mkdir -p "$(dirname "$TOOLS_STATE")"
  f="$(mktemp)"
  [[ -f "$TOOLS_STATE" ]] && awk -F'\t' -v n="$1" '$1 != n' "$TOOLS_STATE" > "$f"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$(_one_line "$5")" "$(_one_line "$6")" \
    "$(date '+%Y-%m-%d %H:%M')" >> "$f"
  install -m 0644 "$f" "$TOOLS_STATE"
  rm -f "$f"
}

# The command a dev tool installs.
dev_tool_cmd() { case "$1" in neovim|lazyvim) echo nvim ;; *) echo "$1" ;; esac; }

# dev_tool_works NAME USER: prints the version if the tool runs for USER (in a
# login shell, as they'd use it), otherwise prints why not and returns 1.
dev_tool_works() {
  local t="$1" u="$2" c out home runner=()
  if user_exists "$u"; then runner=(sudo -u "$u" -H); else u=root; fi
  if [[ "$t" == lazyvim ]]; then
    home="$(user_home "$u")"
    [[ -d "$home/.config/nvim" ]] || { echo "No LazyVim config: $home/.config/nvim is missing"; return 1; }
  fi
  c="$(dev_tool_cmd "$t")"
  # shellcheck disable=SC2016 # $PATH must expand in the user's shell
  if ! out="$(cd / && ${runner[@]+"${runner[@]}"} bash -lc \
       'command -v "$1" >/dev/null || { echo "$1: command not found for $USER (PATH=$PATH)"; exit 127; }
        "$1" --version' _ "$c" 2>&1)"; then
    if [[ "$out" == *"command not found for"* ]] && ! command -v "$c" >/dev/null && [[ ! -e "/usr/local/bin/$c" ]]; then
      echo "$c is missing: not installed, or removed since"
    else
      tail -2 <<< "$out" | tr '\n' ' '; echo
    fi
    return 1
  fi
  # Just the version number when there is one (lazygit prints commit=..., version=...).
  out="$(head -1 <<< "$out")"
  if [[ "$out" =~ ([0-9]+\.[0-9]+(\.[0-9]+)?) ]]; then echo "${BASH_REMATCH[1]}"; else cut -c1-40 <<< "$out"; fi
}

# explain_failure LOG NAME: sets REASON and HINT from what went wrong in LOG.
# shellcheck disable=SC2034 # REASON and HINT are read by the caller
explain_failure() {
  local log="$1" n="$2" last
  last="$(grep -E 'FAIL|^E: |[Ee]rror|not found|Permission denied' "$log" 2>/dev/null | tail -1 \
          | sed -E 's/\x1b\[[0-9;]*m//g; s/^\[[0-9:]+\] FAIL +//')"
  if grep -qi 'rate limit' "$log"; then
    REASON="GitHub API rate limit reached (60 requests/hour per IP)"
    HINT="Wait up to an hour, or add a GitHub token: sudo GITHUB_TOKEN=<token> $OPS_ROOT/checks/fix.sh tool $n"
  elif grep -qiE 'Cannot reach|Could not resolve|Failed to connect|timed out|Temporary failure resolving|Download of .* failed' "$log"; then
    REASON="Couldn't download (no internet, DNS, or the site is down)"
    HINT="Check the internet connection: curl -sI https://github.com | head -1"
  elif grep -q 'Checksum mismatch' "$log"; then
    REASON="Download failed its checksum check (corrupted in transit)"
    HINT="Usually a one-off; if it keeps failing, don't use that release"
  elif grep -qE "Release asset .* not found" "$log"; then
    REASON="This release has no build for this CPU ($(uname -m))"
    HINT="Nothing to fix here; untick $n or wait for a newer release"
  elif grep -q 'No space left' "$log"; then
    REASON="Disk full"
    HINT="Free space first: sudo $OPS_ROOT/checks/fix.sh disk"
  elif grep -qE 'Could not get lock|dpkg was interrupted' "$log"; then
    REASON="The package manager is busy or was interrupted"
    HINT="Run first: sudo dpkg --configure -a"
  elif grep -qE 'Unable to locate package|has no installation candidate' "$log"; then
    REASON="Not packaged for this OS version"
    HINT="Untick $n (remove it from the list)"
  elif grep -q 'Exec format error' "$log"; then
    REASON="The installed binary is for a different CPU"
    HINT="Install it again"
  elif grep -q 'is missing: not installed' "$log"; then
    REASON="The program is missing (not installed, or removed since)"
    HINT="Install it again"
  elif grep -q 'command not found for' "$log"; then
    REASON="Installed, but not in the user's PATH"
    HINT="Open a new SSH session, and check that PATH includes /usr/local/bin"
  elif grep -qE "ADMIN_USER .* does not exist" "$log"; then
    REASON="The login user doesn't exist"
    HINT="Set ADMIN_USER to the user you SSH in as, then retry"
  elif grep -qE 'Port [0-9]+ is used by' "$log"; then
    REASON="$(grep -oE "Port [0-9]+ is used by '[^']+'" "$log" | tail -1)"
    HINT="Stop that program, or don't enable two modules that both serve web ports (app-proxy and nginx)"
  elif grep -qE "Docker isn't running|Cannot connect to the Docker daemon" "$log"; then
    REASON="Docker isn't installed or isn't running"
    HINT="Enable the docker module too, or start it: sudo systemctl start docker"
  elif grep -qE 'No SSH public key in' "$log"; then
    REASON="The login user has no SSH key, so turning off password login would lock you out"
    HINT="Add your key first (from your laptop: ssh-copy-id $ADMIN_USER@<this machine>), or untick ssh-hardening"
  elif grep -qiE 'Temporary failure in name resolution|Could not resolve host' "$log"; then
    REASON="This machine can't look up names (DNS isn't working)"
    HINT="Check /etc/resolv.conf has a working DNS server (your router or AdGuard): getent hosts deb.debian.org"
  elif grep -qiE 'Terminated|Killed|cancel' "$log"; then
    REASON="Interrupted before it finished"
    HINT="Run it again and let it finish (LazyVim can take a few minutes)"
  else
    REASON="${last:-Failed; see /var/log/ops-bootstrap.log}"
    HINT="Full output: /var/log/ops-bootstrap.log"
  fi
}

# die_fix WHAT FIX: stop with what went wrong and what to do about it. bootstrap.sh
# and the ops UI show the "How to fix" line prominently.
die_fix() {
  printf '%s[%s] FAIL%s %s\n' "$C_RED" "$(_ts)" "$C_RESET" "$1" >&2
  printf '%s     How to fix:%s %s\n' "$C_YELLOW" "$C_RESET" "$2" >&2
  exit 1
}

# hint TEXT: a "How to fix" line after a WARN, for problems that don't stop the run.
hint() { printf '%s     How to fix:%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }

# True inside a container (e.g. a Proxmox LXC). The Proxmox host then owns the
# kernel, swap and clock, so modules skip or soften those parts.
in_container() {
  if command -v systemd-detect-virt >/dev/null; then systemd-detect-virt -cq && return 0; fi
  grep -qa 'container=' /proc/1/environ 2>/dev/null
}

tailscale_online() {
  command -v tailscale >/dev/null &&
    tailscale status --json 2>/dev/null | grep -Eq '"BackendState": *"Running"'
}

user_exists() { id "$1" >/dev/null 2>&1; }

user_home() { getent passwd "$1" | cut -d: -f6; }

# The port(s) sshd is configured to listen on right now.
current_ssh_ports() {
  mkdir -p /run/sshd
  sshd -T 2>/dev/null | awk '$1 == "port" { print $2 }' | sort -u
}

# Write a file only if its content changed. Returns 0 if written, 1 if unchanged.
write_if_changed() {
  local dest="$1" mode="${2:-0644}" tmp
  tmp="$(mktemp)"
  cat > "$tmp"
  if [[ -f "$dest" ]] && cmp -s "$tmp" "$dest"; then
    rm -f "$tmp"
    return 1
  fi
  install -m "$mode" -D "$tmp" "$dest"
  rm -f "$tmp"
  return 0
}

# --- Docker storage ----------------------------------------------------------------
# Used by modules/70-docker.sh, checks/clean.sh and checks/audit.sh. Never touches
# volumes (databases, uploads), never 'image prune -a' (older images for a rollback),
# never deletes files in /var/lib/docker by hand.

# A size as Docker prints it (37.96GB, 512MB, 1.2kB, 0B, 10GiB) -> bytes. Unknown -> 0.
docker_bytes() {
  awk -v s="$1" 'BEGIN {
    if (match(s, /^[0-9.]+/) == 0) { print 0; exit }
    n = substr(s, 1, RLENGTH); u = toupper(substr(s, RLENGTH + 1)); sub(/I?B$/, "", u)
    m = 1
    if (u == "K") m = 1024; else if (u == "M") m = 1024^2; else if (u == "G") m = 1024^3
    else if (u == "T") m = 1024^4; else if (u != "") { print 0; exit }
    printf "%.0f\n", n * m }'
}

# What daemon.json gets (a jq program; $max = the cap, $fresh = no file before):
# - log limits, if json-file logs (Docker's default) have none: without them a log
#   grows forever. (New containers only: running ones keep what they started with.)
# - the build-cache cap, unless a cap or a GC policy of its own is already there. A
#   defaultKeepStorage alone stays, with the cap next to it: Docker reads that old
#   name as defaultReservedSpace, a floor it never trims below, not a cap.
# - on a new file, live-restore: restarting Docker then leaves containers running.
# Every other setting stays as it is.
DOCKER_DAEMON_JQ='
  (if ((.["log-driver"] // "json-file") == "json-file") and (((.["log-opts"] // {}) | has("max-size")) | not)
   then .["log-driver"] = "json-file" | .["log-opts"] = ((.["log-opts"] // {}) + {"max-size": "10m", "max-file": "3"})
   else . end)
  | (if $max == "" then .
     elif ((.builder.gc // {}) | keys | map(ascii_downcase) | any(. == "defaultmaxusedspace" or . == "policy")) then .
     else .builder.gc = ((.builder.gc // {}) | if has("enabled") then . else . + {"enabled": true} end
                        | . + {"defaultMaxUsedSpace": $max})
     end)
  | (if $fresh then . + {"live-restore": true} else . end)'

# Merge the settings above into daemon.json (default /etc/docker/daemon.json), keeping
# everything else: back up the old file, check the new one with 'dockerd --validate',
# then put it in place. A file that isn't valid JSON, or a failed check, leaves the old
# file as it is. Restarts Docker only if the file changed (docker_restart_safely).
# Nothing happens without Docker. Returns 1 only when something stopped the change.
docker_daemon_apply() {
  local f="${1:-/etc/docker/daemon.json}" max="${DOCKER_BUILD_CACHE_MAX:-}" cur fresh=false new tmp out bak
  command -v docker >/dev/null || { info "Docker isn't installed: nothing to set"; return 0; }
  command -v jq >/dev/null || { err "jq is missing, so $f was left as it is"; return 1; }
  if [[ -n "$max" && ! "$max" =~ ^[0-9]+(\.[0-9]+)?([kKmMgGtT]([iI]?[bB])?|[bB])?$ ]]; then
    err "DOCKER_BUILD_CACHE_MAX='$max' isn't a size like 10GB: $f left as it is"; return 1
  fi
  if [[ -s "$f" ]]; then
    cur="$(cat "$f")"
    jq -e 'type == "object"' >/dev/null 2>&1 <<< "$cur" ||
      { err "$f isn't valid JSON, so it was left as it is. See what's wrong: jq . $f"; return 1; }
  else
    cur='{}'; fresh=true
  fi
  new="$(jq --arg max "$max" --argjson fresh "$fresh" "$DOCKER_DAEMON_JQ" <<< "$cur")" ||
    { err "Couldn't merge the settings into $f: left as it is"; return 1; }
  if [[ "$fresh" == false && "$(jq -S . <<< "$cur")" == "$(jq -S . <<< "$new")" ]]; then
    ok "$f already has log limits and a build-cache cap"
    return 0
  fi
  tmp="$(mktemp)"; printf '%s\n' "$new" > "$tmp"
  if ! dockerd --help 2>&1 | grep -q -- '--validate'; then
    rm -f "$tmp"; err "This dockerd can't check a config (--validate, Docker 23+): $f left as it is"; return 1
  fi
  if ! out="$(dockerd --validate --config-file="$tmp" 2>&1)"; then
    rm -f "$tmp"; err "Docker rejected the new $f, so the old one stays: $(_one_line "$out")"; return 1
  fi
  if [[ "$fresh" == false ]]; then
    bak="$f.bak-$(date +%Y%m%d-%H%M%S)"; cp -p "$f" "$bak"; info "Old settings kept in $bak"
  fi
  install -m 0644 -D "$tmp" "$f"; rm -f "$tmp"
  ok "Updated $f (log limits, build cache capped at $(jq -r '.builder.gc.defaultMaxUsedSpace // "its own setting"' "$f"))"
  docker_restart_safely
}

# Restart Docker to load daemon.json, without stopping containers by surprise: right
# away if nothing would stop (live-restore on, or nothing running); otherwise ask in
# a terminal, and with no one to ask, leave it and say how.
docker_restart_safely() {
  local live running a=""
  if ! systemctl is-active --quiet docker; then info "Docker isn't running: the settings apply when it starts"; return 0; fi
  live="$(docker info -f '{{.LiveRestoreEnabled}}' 2>/dev/null || true)"
  running="$(docker ps -q 2>/dev/null | wc -l | tr -d ' ')"
  if [[ "$live" == true || "$running" == 0 ]]; then
    systemctl restart docker && ok "Restarted Docker ($([[ "$live" == true ]] && echo "live-restore: containers kept running" || echo "no containers were running"))"
    return 0
  fi
  warn "live-restore isn't on, so restarting Docker stops the $running running container(s) for a moment"
  [[ -t 0 ]] && read -rp "Restart Docker now? [y/N] " a
  if [[ "$a" =~ ^[yY] ]]; then
    systemctl restart docker && ok "Restarted Docker"
  else
    warn "Docker wasn't restarted: the new settings apply at its next restart (sudo systemctl restart docker)"
  fi
}

# Clean what Docker can rebuild or no longer uses: build cache unused for 7 days, and
# dangling images (no name: what an update leaves behind). Prints what it freed.
docker_tidy() {
  local out
  command -v docker >/dev/null && docker info >/dev/null 2>&1 || return 0
  out="$(docker builder prune -af --filter until=168h 2>&1 | awk '/reclaimed/ { print $NF }')"
  info "Build cache unused for 7 days: freed ${out:-0B}"
  out="$(docker image prune -f 2>&1 | awk '/reclaimed/ { print $NF }')"
  info "Images with no name (left over from updates): freed ${out:-0B}"
}
