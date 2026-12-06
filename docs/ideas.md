# Fixes and ideas

Known problems and next steps, most important first. Each item says why it matters
and where to start. When one is done, delete it here, both its line in the checklist and
its section (git history keeps the record).

## Checklist

For reviewing at a glance. The numbers match the sections below.

**Fix first**
- [ ] 1. IPv6 DNS from the router breaks `home.internal`
- [ ] 2. Backups: the Proxmox side (vzdump job, `/srv/data`, off-site copy, live DB dumps, a tested restore)
- [ ] 3. Firewall for LXCs, done by Proxmox
- [ ] 4. Lint scripts in CI (needs shellcheck)

**Important next**
- [ ] 5. Audit & fix check app-proxy and AdGuard
- [ ] 6. Update and remove machines from the UI
- [ ] 7. DNS has a single point of failure
- [ ] 8. Tailscale on LXCs, and the remaining manual steps

**New features**
- [ ] 9. `ops-app` with no arguments opens the UI on its Apps page
- [ ] 10. Apps in the menu everywhere, with "install app-proxy" when it's missing
- [ ] 11. `sudo ops` from any folder
- [ ] 12. The docs as a website (GitHub Pages)

**Smaller fixes**
- [ ] `PROXY_TLS=cloudflare` is untested
- [ ] Deploys need the TUI or a shell (no webhook)
- [ ] `ops-app deploy` guesses `.env` values from names
- [ ] Shared proxy network: apps can reach each other
- [ ] Kontor trusts `X-Forwarded-For` from any proxied app
- [ ] The "IP in use" check relies on ping
- [ ] The AdGuard password is in a plain-text file
- [ ] `ops-app upgrade nextcloud`, one major version at a time
- [ ] No Proxmox mode in `setup.sh`
- [ ] Jellyfin without QuickSync
- [ ] Immich's database image is pinned by hand

## Fix first

### 1. IPv6 DNS from the router breaks `home.internal`
The STC router announces its own DNS over IPv6, apart from the DHCP (IPv4) setting.
Devices then ask it for `*.home.internal`, get "doesn't exist", and every local name
fails at random. Today's workaround: AdGuard's IPv6 address as the router's IPv6 DNS,
but that address carries STC's prefix, which can change. Options:
- give the AdGuard LXC a stable IPv6 the router can announce (a ULA like `fd00::2`, if
  the router offers ULA), or announce no IPv6 DNS at all if the router allows it;
- `ops-app doctor` (or a check on the dns machine) warns when a device-facing DNS answer
  for `ca.home.internal` is missing, and prints AdGuard's current IPv6 address.

### 2. Backups: the Proxmox side
App-level backups now exist (`ops-app backup`, nightly, including Caddy's CA). What's
still missing:
- On the Proxmox host: the nightly vzdump job onto the `hdd` storage was made by hand in
  the GUI (walkthrough, step 9). Make it part of the flow (`pvesh create /cluster/backup`).
- **`/srv/data` has no backup at all** (media, photos, Nextcloud files): it's left out of
  app backups on purpose (size) and out of vzdump (same drive). It needs its own copy,
  e.g. restic/rclone to a USB drive or B2, at least for `photos/` and `nextcloud/`.
- An off-site copy of `/srv/backups` (rclone to S3/R2/B2), encrypted (e.g. `age`).
  Backups contain `.env` secrets and keys like Kontor's `master.key` in the clear.
- `ops-app backup` stops each app for a few seconds. Apps with a database container could
  instead dump it (`pg_dump`/`mysqldump`) live. A per-app hook would allow that.
- A tested restore on a fresh VM, written down.

### 3. Firewall for LXCs, done by Proxmox
UFW may not run inside an unprivileged container. The module then only warns.
Better: let a recipe list its open ports (e.g. `PVE_FIREWALL_ALLOW="22/tcp 53 80/tcp"`),
and have `new-machine.sh` turn on the Proxmox firewall for that guest with those rules
(`pvesh` under `/nodes/<node>/lxc/<id>/firewall`). It then works the same whether or
not UFW works inside.

### 4. Lint scripts in CI
CI runs `go vet` only when the UI changes. Nothing checks the bash scripts, and
shellcheck wasn't available when this work was written. Add a workflow on every push:
`shellcheck -x` on `bootstrap.sh setup.sh lib/ modules/ checks/ proxmox/ apps/ops-app`,
`bash -n`, `go vet`, and a dry run of `new-machine.sh` against mocks of `pct`/`qm`/`pvesh`
(the ones used during development are easy to rebuild).

## Important next

### 5. Audit & fix don't know the new modules
`checks/audit.sh` has no checks for app-proxy or AdGuard. Add checks, with fixes in
`checks/fix.sh`:
- Caddy is running and its config is valid (`ops-app doctor` already does this);
- no container except Caddy publishes ports;
- the root certificate is exported;
- AdGuard answers on port 53, and its rewrites match `ADGUARD_REWRITES`.

### 6. Update and remove machines from the UI
- **Update**: `proxmox/new-machine.sh --refresh <id>` does it from the shell (keeps the
  machine's `clients/<name>.env`). Add it to the UI as "Machines → update".
- **Remove**: there's no delete. When a guest is destroyed in Proxmox, its file in
  `/etc/ops-scripts/machines/` stays, and `--list` shows it as "deleted". Add "remove",
  which also drops its AdGuard name.

### 7. DNS has a single point of failure
If the AdGuard LXC is down, every device loses DNS. Options: a second AdGuard LXC
kept in sync (adguardhome-sync), handed out by DHCP as the secondary DNS server;
or the router as the secondary (but that skips ad blocking and local names).

### 8. Tailscale on LXCs, and the remaining manual steps
- Tailscale inside an unprivileged LXC needs `/dev/net/tun` passed through (a line
  in `/etc/pve/lxc/<id>.conf`). Recipes can't do that yet, so keep Tailscale on the
  apps VM for now.
- Approving subnet routes and setting split DNS (`home.internal` → AdGuard) are manual
  steps in the Tailscale admin console. They could be automated with an API key.

## New features

### 9. `ops-app` with no arguments opens the UI on its Apps page
`ops-app` alone only prints its help today. In a terminal, it could start the ops UI
straight on the **Apps** page (`/opt/ops-scripts/ops --page apps`, a new flag in
`tui/main.go`), so the apps VM has a dashboard for apps without a second UI to maintain.
`ops-app help` and every subcommand stay as they are, for scripts. Missing pieces on the
Apps page compared to `ops-app help` (rollback, remove, route, logs...) get added there.

### 10. Apps in the menu everywhere, with "install app-proxy" when it's missing
The Apps item only shows when `ops-app` is installed. Show it always: where app-proxy is
missing, the page explains what it is (Caddy + `ops-app`, needs Docker, takes ports
80/443, not together with nginx), asks for `APPS_DOMAIN`, and runs
`bootstrap.sh --only docker,app-proxy`. On a Proxmox host, it points to New machine →
apps instead, since apps belong in the apps VM, not on the host.

### 11. `sudo ops` from any folder
Install a small `/usr/local/bin/ops` that runs the repo's `./ops` (the way `ops-app` is
installed), so you don't need to `cd` into the repo first. Done by a module or by `./ops`
itself on first run.

### 12. The docs as a website (GitHub Pages)
The docs are already Markdown with relative links, so a site is cheap: MkDocs Material
built by a GitHub Actions workflow, with search and a sidebar. It needs Pages turned on in
the repo settings (source: GitHub Actions). Check first that nothing in `docs/` is too
personal to publish (the walkthrough has real addresses from the home network).

## Smaller fixes

- **`PROXY_TLS=cloudflare` is untested**: the xcaddy build and DNS challenge haven't
  been run. Also: this Caddy version has no `prefer_wildcard`, so each app gets its
  own certificate, and with real certificates every app name shows up in public
  Certificate Transparency logs. Fix: one `*.domain` site block that routes by host.
- **Deploys need the TUI or a shell**: there's no webhook, so a `git push` doesn't
  deploy. An `ops-app update` timer, or a webhook receiver behind Caddy, could do that.
  Keep it off by default: an update can change data, so it should be deliberate.
- **`ops-app deploy` guesses from names**: which `.env` names get the app's address
  and which get random secrets is decided by their names (see `env_kind`). Unusual names
  aren't filled. `ops-app env` lists them, and you fill them in by hand.
- **Shared proxy network**: every proxied app can reach every other proxied app on it.
  Fine for your own apps. For an app you trust less, give it its own network with Caddy.
- **Kontor's trusted proxy**: with `KONTOR_TRUST_PROXY=1`, another app on the proxy
  network could fake `X-Forwarded-For`. Kontor could trust only the proxy subnet
  (`PROXY_SUBNET`).
- **The "IP in use" check** pings the address. Devices that ignore ping pass it.
  Suggest a DHCP reservation, or an address outside the router's DHCP range (the UI says so).
- **The AdGuard password** is stored in plain text in `/root/adguard-admin.txt` (root-only).
  Consider showing it once, then deleting the file.
- **Nextcloud upgrades**: the template pins `nextcloud:32`, and Nextcloud can't skip
  major versions. Add `ops-app upgrade nextcloud`, which steps one major version at a time.
- **No Proxmox mode in `setup.sh`**: the whiptail fallback menu only does single-machine
  setup. `proxmox/new-machine.sh` works from the shell meanwhile.
- **Jellyfin without QuickSync**: the N100's iGPU isn't passed to the apps VM, so video
  conversion is CPU-only (slow for 4K). PCI passthrough of the iGPU (or Jellyfin in an LXC
  with `/dev/dri`) would fix it; the template has the `devices:` lines commented out.
- **Immich's database image is pinned by hand** in the template; check it against
  Immich's own compose file when Immich changes it (their release notes say so).
- **The Proxmox host's own hints**: everything printed on the Proxmox host must work
  as root without `sudo` (Proxmox doesn't ship it). Keep it that way in new messages.
