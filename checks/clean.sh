#!/usr/bin/env bash
# Disk space: what takes it for no reason, and a safe clean-up of that.
#
#   sudo checks/clean.sh          what uses space and what a clean frees; changes nothing
#                                 (in a terminal it then asks whether to clean)
#   sudo checks/clean.sh --yes    clean without asking
#
# Cleans only what's rebuilt or downloaded again by itself, or no longer used:
#   - Docker build cache unused for 7 days, and images with no name (left over from
#     updates). Never volumes (databases, uploads), never tagged images (rollbacks).
#   - apt's download cache, and packages nothing needs any more (apt autoremove).
#   - the system log (journal) beyond 200 MB.
# Big folders and unused Docker volumes are only shown: what to do with them is yours.
set -uo pipefail
# shellcheck source=../lib/common.sh
. "$(dirname "$0")/../lib/common.sh"
require_root; require_supported_os; load_config

YES=0
case "${1:-}" in
  --yes|-y) YES=1 ;;
  "") ;;
  *) die "Usage: sudo $0 [--yes]" ;;
esac

docker_up() { command -v docker >/dev/null && docker info >/dev/null 2>&1; }
avail() { df --output=avail -B1 "$1" 2>/dev/null | tail -1 | tr -d ' '; }
human() { numfmt --to=iec --suffix=B "${1:-0}" 2>/dev/null || echo "${1:-0}B"; }

# --- What takes space ------------------------------------------------------------
section "Disk space on $(hostname)"
df -h --output=target,size,used,avail,pcent / 2>/dev/null
mountpoint -q /srv/data 2>/dev/null && df -h --output=target,size,used,avail,pcent /srv/data | tail -1

if docker_up; then
  section "Docker"
  docker system df
  cache="$(docker system df --format '{{.Type}}\t{{.Size}}' 2>/dev/null | awk -F'\t' '$1 == "Build Cache" { print $2 }')"
  cap="$(jq -r '.builder.gc.defaultMaxUsedSpace // empty' /etc/docker/daemon.json 2>/dev/null || true)"
  if [[ -n "$cap" ]]; then info "Build cache: ${cache:-0B}, capped at $cap (Docker trims above it by itself)"
  else warn "Build cache: ${cache:-0B}, with no cap. Set one: sudo bash $OPS_ROOT/modules/70-docker.sh"; fi
  dangling="$(docker images -qf dangling=true 2>/dev/null | wc -l | tr -d ' ')"
  info "Images with no name (left over from updates): $dangling"
  vols="$(docker volume ls -qf dangling=true 2>/dev/null | wc -l | tr -d ' ')"
  if (( vols > 0 )); then
    info "Volumes no container uses: $vols. NOT cleaned: they may hold data. See them: docker volume ls -f dangling=true"
  fi
elif command -v docker >/dev/null; then
  section "Docker"
  info "Docker isn't running: skipped"
fi

section "System"
info "apt download cache: $(du -sh /var/cache/apt/archives 2>/dev/null | cut -f1)"
info "Packages nothing needs any more: $(apt-get -s autoremove 2>/dev/null | grep -c '^Remv')"
if command -v journalctl >/dev/null; then
  info "System log (journal): $(journalctl --disk-usage 2>/dev/null | grep -oE '[0-9.]+[KMGT]?B?' | head -1) (cleaned down to 200M)"
fi

section "Biggest folders on / (shown only)"
timeout 60 nice du -xh --max-depth=2 /var /home /root /opt /srv /usr 2>/dev/null | sort -rh | head -10 ||
  info "(took too long; skipped)"

# --- Clean -------------------------------------------------------------------------
if (( ! YES )); then
  echo
  a=""
  [[ -t 0 ]] && read -rp "Clean now (Docker cache and old images, apt cache, unused packages, journal)? [y/N] " a
  if [[ ! "$a" =~ ^[yY] ]]; then
    # The ops UI asks next itself.
    [[ -n "${OPS_UI:-}" ]] || info "Nothing changed. Clean with: sudo $OPS_ROOT/checks/clean.sh --yes"
    exit 0
  fi
fi

section "Cleaning"
before_root="$(avail /)"
before_docker=""
if docker_up; then
  droot="$(docker info -f '{{.DockerRootDir}}' 2>/dev/null)"
  before_docker="$(avail "$droot")"
  docker_tidy
fi
apt_get clean && info "apt download cache: emptied"
apt_get autoremove --purge >/dev/null && info "Packages nothing needs: removed"
command -v journalctl >/dev/null && journalctl --vacuum-size=200M >/dev/null 2>&1 && info "System log: down to 200M at most"

freed=$(( $(avail /) - before_root ))
ok "Freed on /: $(human $(( freed > 0 ? freed : 0 ))) (free now: $(human "$(avail /)"))"
if [[ -n "$before_docker" && "$(df --output=target "$droot" | tail -1)" != "$(df --output=target / | tail -1)" ]]; then
  freed=$(( $(avail "$droot") - before_docker ))
  ok "Freed on Docker's disk: $(human $(( freed > 0 ? freed : 0 )))"
fi
