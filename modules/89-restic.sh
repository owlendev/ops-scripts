#!/usr/bin/env bash
# Encrypted copies of folders to a USB drive or the cloud (restic), nightly.
# What: RESTIC_PATHS (default /srv/data and the app backups in /srv/backups). Where:
# RESTIC_REPOSITORY. Copies are encrypted with RESTIC_PASSWORD: keep that safe elsewhere.
# Adds the ops-restic command (backup, snapshots, restore, check, status).
set -euo pipefail
# shellcheck source=../lib/common.sh
. "$(dirname "$0")/../lib/common.sh"
require_root; require_supported_os; load_config

ETC=/etc/ops-restic
[[ -n "$RESTIC_REPOSITORY" ]] || die_fix "RESTIC_REPOSITORY is empty: where should the copies go?" \
  "Set it in this machine's settings, e.g. RESTIC_REPOSITORY=/mnt/usb/restic (a mounted drive), b2:my-bucket:home or s3:s3.amazonaws.com/my-bucket"
ensure_packages restic
install -d -m 700 "$ETC"

# --- The password: given, kept from last time, or new ----------------------------------
new_pw=0
if [[ -n "$RESTIC_PASSWORD" ]]; then
  printf '%s\n' "$RESTIC_PASSWORD" | write_if_changed "$ETC/password" 0600 || true
elif [[ ! -s "$ETC/password" ]]; then
  openssl rand -base64 24 | write_if_changed "$ETC/password" 0600 || true
  new_pw=1
fi

# --- Settings for ops-restic (root only: the cloud login is in it) -----------------------
# Cloud login lines from last time stay when RESTIC_ENV isn't given again.
extra="$(tr ' ' '\n' <<< "$RESTIC_ENV" | grep '=' || true)"
if [[ -z "$extra" && -r "$ETC/env" ]]; then
  extra="$(sed -n '/^# Cloud login/,$p' "$ETC/env" | grep -v '^#' || true)"
else
  extra="$(while IFS= read -r kv; do [[ -n "$kv" ]] && printf '%s=%q\n' "${kv%%=*}" "${kv#*=}"; done <<< "$extra")"
fi
{
  echo "# Managed by ops-scripts (modules/89-restic.sh): change this machine's settings and re-run it."
  printf 'RESTIC_REPOSITORY=%q\n' "$RESTIC_REPOSITORY"
  printf 'RESTIC_PASSWORD_FILE=%q\n' "$ETC/password"
  printf 'RESTIC_CACHE_DIR=%q\n' /var/cache/restic
  printf 'OPS_RESTIC_PATHS=%q\n' "$RESTIC_PATHS"
  printf 'OPS_RESTIC_EXCLUDE=%q\n' "$RESTIC_EXCLUDE"
  printf 'OPS_RESTIC_KEEP=%q\n' "$RESTIC_KEEP"
  echo "# Cloud login (RESTIC_ENV)"
  [[ -n "$extra" ]] && printf '%s\n' "$extra"
} | write_if_changed "$ETC/env" 0600 || true
install -m 0755 "$OPS_ROOT/apps/ops-restic" /usr/local/bin/ops-restic
ok "Installed ops-restic (try: sudo ops-restic help)"

# --- The repository: make it once -----------------------------------------------------------
# shellcheck disable=SC1091  # written just above
run_restic() { ( set -a; . "$ETC/env"; set +a; restic "$@" ); }
if [[ "$RESTIC_REPOSITORY" == /* ]]; then
  d="$RESTIC_REPOSITORY"; while [[ ! -e "$d" ]]; do d="$(dirname "$d")"; done
  if [[ "$(findmnt -n -o TARGET -T "$d")" == / ]]; then
    warn "$RESTIC_REPOSITORY is on the system disk, not a separate drive: the copies wouldn't survive that disk dying."
    hint "Mount the USB drive first (e.g. at /mnt/usb, in /etc/fstab with nofail), then re-run this module. Nightly copies refuse to run until then."
    exit 3
  fi
fi
if run_restic cat config >/dev/null 2>&1; then
  ok "Repository ready: $RESTIC_REPOSITORY"
else
  out="$(run_restic init 2>&1)" || die_fix "Couldn't create the repository at $RESTIC_REPOSITORY: $(tail -1 <<< "$out")" \
    "Check the address and the cloud login (RESTIC_ENV), or that the drive is mounted and writable"
  ok "Repository created: $RESTIC_REPOSITORY"
fi
if (( new_pw )); then
  warn "A password was generated: $ETC/password. Without it the copies CAN'T be read, so save it elsewhere now (a password manager):"
  hint "sudo cat $ETC/password"
fi

# --- Nightly -------------------------------------------------------------------------------
[[ "$RESTIC_TIME" =~ ^[0-2][0-9]:[0-5][0-9]$ ]] || die_fix "RESTIC_TIME '$RESTIC_TIME' isn't a time" "Use HH:MM, e.g. 04:30"
write_if_changed /etc/systemd/system/ops-restic.service 0644 <<UNIT || true
# Managed by ops-scripts (modules/89-restic.sh)
[Unit]
Description=Encrypted copy of $RESTIC_PATHS (ops-restic backup)
After=network-online.target ops-app-backup.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/ops-restic backup
Nice=10
IOSchedulingClass=idle
UNIT
write_if_changed /etc/systemd/system/ops-restic.timer 0644 <<UNIT || true
# Managed by ops-scripts (modules/89-restic.sh)
[Unit]
Description=Nightly encrypted copy (ops-restic)

[Timer]
OnCalendar=*-*-* $RESTIC_TIME:00
RandomizedDelaySec=10m
Persistent=true

[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --now ops-restic.timer >/dev/null 2>&1
ok "Nightly at $RESTIC_TIME: $RESTIC_PATHS → $RESTIC_REPOSITORY (keeps: $RESTIC_KEEP)"
info "First copy now (can take long): sudo ops-restic backup    Later: sudo ops-restic status"
