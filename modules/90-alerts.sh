#!/usr/bin/env bash
# Message to your phone when a backup, update or audit fails (ntfy).
# Watches the nightly jobs (app backups, copies elsewhere, automatic app updates) and runs
# the audit daily, sending only problems that are new. Where: ALERTS_URL, a topic on ntfy.sh
# or your own ntfy server. Adds the ops-alert command (test, send, status).
set -euo pipefail
# shellcheck source=../lib/common.sh
. "$(dirname "$0")/../lib/common.sh"
require_root; require_supported_os; load_config

ETC=/etc/ops-alert
[[ -n "$ALERTS_URL" ]] || die_fix "ALERTS_URL is empty: where should messages go?" \
  "Install the ntfy app, subscribe to a topic with a long random name, and set ALERTS_URL=https://ntfy.sh/<that name> in this machine's settings"
[[ "$ALERTS_URL" =~ ^https?://[^/[:space:]]+/[A-Za-z0-9_-]+$ ]] || die_fix "ALERTS_URL isn't a topic address" \
  "It looks like https://ntfy.sh/home-x7Kq2mVb9T: the server, then one topic name (letters, digits, - and _)"
[[ "$ALERTS_AUDIT_TIME" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ || "$ALERTS_AUDIT_TIME" == off ]] ||
  die_fix "ALERTS_AUDIT_TIME '$ALERTS_AUDIT_TIME' isn't a time" "Use HH:MM, e.g. 08:00, or off"
topic="${ALERTS_URL##*/}"
if [[ "$ALERTS_URL" == *"//ntfy.sh/"* && -z "$ALERTS_TOKEN" && ${#topic} -lt 12 ]]; then
  warn "The topic '$topic' is short: on ntfy.sh, anyone who guesses a topic's name can read it."
  hint "Use a long random one, e.g. home-$(openssl rand -hex 8), here and in the ntfy app"
fi
ensure_packages curl jq

# --- Settings (root only) and the command -------------------------------------------------
# The token stays from last time when it isn't given again, unless the server is another
# one now: it mustn't get the old one's token.
if [[ -z "$ALERTS_TOKEN" && -r "$ETC/env" ]]; then
  # shellcheck disable=SC1091
  ALERTS_TOKEN="$(new="${ALERTS_URL%/*}"; . "$ETC/env"; [[ "${ALERTS_URL%/*}" != "$new" ]] || printf '%s' "${ALERTS_TOKEN:-}")"
fi
install -d -m 700 "$ETC"
{
  echo "# Managed by ops-scripts (modules/90-alerts.sh): change this machine's settings and re-run it."
  printf 'ALERTS_URL=%q\n' "$ALERTS_URL"
  printf 'ALERTS_TOKEN=%q\n' "$ALERTS_TOKEN"
  printf 'OPS_SCRIPTS_DIR=%q\n' "$OPS_ROOT"
} | write_if_changed "$ETC/env" 0600 || true
install -m 0755 "$OPS_ROOT/apps/ops-alert" /usr/local/bin/ops-alert
ok "Installed ops-alert (try: sudo ops-alert help)"

# --- When a nightly job fails ---------------------------------------------------------------
write_if_changed /etc/systemd/system/ops-alert@.service 0644 <<'UNIT' || true
# Managed by ops-scripts (modules/90-alerts.sh)
[Unit]
Description=Send an alert: %i failed
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/ops-alert unit %i
UNIT
# Added next to each job's own unit file, so those modules don't need to know about this
# one. For a job that isn't installed (yet), it does nothing.
for unit in ops-app-backup ops-app-auto ops-restic; do
  write_if_changed "/etc/systemd/system/$unit.service.d/ops-alert.conf" 0644 <<'UNIT' || true
# Managed by ops-scripts (modules/90-alerts.sh)
[Unit]
OnFailure=ops-alert@%N.service
UNIT
done

# --- The daily audit ------------------------------------------------------------------------
if [[ "$ALERTS_AUDIT_TIME" == off ]]; then
  systemctl disable --now ops-alert-audit.timer >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/ops-alert-audit.{service,timer}
  systemctl daemon-reload
  info "No daily audit (ALERTS_AUDIT_TIME=off): only failed jobs send a message"
else
  write_if_changed /etc/systemd/system/ops-alert-audit.service 0644 <<'UNIT' || true
# Managed by ops-scripts (modules/90-alerts.sh)
[Unit]
Description=Run the audit and send what newly fails (ops-alert audit)
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/ops-alert audit
Nice=10
UNIT
  write_if_changed /etc/systemd/system/ops-alert-audit.timer 0644 <<UNIT || true
# Managed by ops-scripts (modules/90-alerts.sh)
[Unit]
Description=Daily audit (ops-alert)

[Timer]
OnCalendar=*-*-* $ALERTS_AUDIT_TIME:00
RandomizedDelaySec=5m
Persistent=true

[Install]
WantedBy=timers.target
UNIT
  systemctl daemon-reload
  systemctl enable --now ops-alert-audit.timer >/dev/null 2>&1
  ok "Audit daily at $ALERTS_AUDIT_TIME; you get a message only when something new fails"
fi
ok "Failed nightly jobs send a message"
info "Try it now: sudo ops-alert test"
