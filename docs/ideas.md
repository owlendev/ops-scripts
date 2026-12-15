# Fixes and ideas

Known problems and next steps, most important first. Each item says why it matters
and where to start. When one is done, delete it here, both its line in the checklist and
its section (git history keeps the record).

## Checklist

For reviewing at a glance. The numbers match the sections below.

**Fix first**
- [ ] 1. IPv6 DNS: turn on AdGuard's fixed address and point the router at `fd53::53` (code done; needs the router)
- [ ] 2. Backups: turn on the encrypted copies and run a restore drill (code done; needs a place for the copies)

**Smaller fixes**
- [ ] Try the new machine, DNS and Tailscale features on the real setup
- [ ] `PROXY_TLS=cloudflare` is untested
- [ ] Deploys need the TUI or a shell (no webhook)
- [ ] `ops-app deploy` guesses `.env` values from names
- [ ] Shared proxy network: apps can reach each other
- [ ] Kontor trusts `X-Forwarded-For` from any proxied app
- [ ] The "IP in use" check relies on ping
- [ ] Jellyfin without QuickSync
- [ ] Immich's database image is pinned by hand
- [ ] App backups stop apps with a database (a live dump would avoid it)

## Fix first

### 1. IPv6 DNS: point the router at the fixed address
The STC router announces a DNS server over IPv6 too, apart from DHCP. When that isn't AdGuard,
`*.home.internal` fails now and then. AdGuard's own IPv6 address carries STC's prefix, which
changes, so the router can't point at it for long. **Done in code:** `ADGUARD_IPV6=auto` (on in
the `dns` recipe) gives the AdGuard machine the fixed address `fd53::53` (`dns2`: `fd53::54`), and
radvd there announces `fd53::/64` so devices can reach it; Proxmox's firewall lets that through
(`radv`); the audit checks the address is up (`adguard.fixed6`) and says what to put in the router.
**Left, by hand** (walkthrough step 4 has the details):
1. Inside the dns machine, add `ADGUARD_IPV6=auto` to `/opt/ops-scripts/clients/dns.env`; on the
   Proxmox host: **Machines → dns → Update** (the same for `dns2`, if it exists).
2. Router → IPv6/LAN page: IPv6 DNS server `fd53::53` (secondary `fd53::54`), or announce none.
3. On a laptop, after Wi-Fi off/on: `resolvectl dns` lists only AdGuard; `dig kontor.home.internal
   @fd53::53` answers. Then the audit on the dns machine passes `adguard.fixed6` and `adguard.ipv6`.
If the router won't take a `fd…` address as its IPv6 DNS and can't announce none, the fallback is
turning off IPv6 on the LAN.

### 2. Backups: turn them on and run a restore drill
**Done in code:** the nightly Proxmox job, encrypted copies elsewhere (`restic` module,
`ops-restic`), a restore drill (`ops-restic test-restore`: restores, verifies, times it; the audit
warns until one is done and after 6 months), and `ops-app restore` on a new VM says how to make the
app again first. **Left, by hand:**
1. Pick where the copies go: a USB drive mounted with `nofail` in `/etc/fstab`, or a B2/S3 bucket.
2. On the apps VM: `ENABLE_RESTIC=yes` and `RESTIC_REPOSITORY=…` in its settings, run the module
   ([Copies elsewhere](homelab/README.md#copies-elsewhere-restic)), save `/etc/ops-restic/password`
   in a password manager, and make the first copy: `sudo ops-restic backup`.
3. `sudo ops-restic test-restore`, and write the time it printed here.
4. Once: restore one app from `ops-app backup` on a throwaway VM (the steps under "When the apps VM
   is gone" in the same page), then delete that VM.

## Smaller fixes

- **Try the new features on the real setup**: these were written and checked against stand-ins
  for `pct`/`qm`/`pvesh` and AdGuard, not on the N100 yet: **Machines → Update / Delete / Forget**,
  a second AdGuard machine (`dns2`) copying the first (adguardhome-sync), `/dev/net/tun` for
  Tailscale in an LXC, the Proxmox firewall for containers, `--backup-job`, the `restic`
  module (only tested with a stand-in restic), the Tailscale API steps
  (`TAILSCALE_API_KEY`, and the OAuth client `TAILSCALE_OAUTH_CLIENT_*`), and the new audit checks for Caddy and AdGuard, the fixed IPv6 address with radvd (only tried in a
  Docker container), `ops-app upgrade` on a real Nextcloud, and the
  Machines menu in `setup.sh` (the fallback menu, on the Proxmox host). Each prints how to fix it when it fails; remove this line once they've run.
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
- **App backups stop apps with a database**: `ops-app backup` stops each app for a few seconds.
  Apps with a database container could instead dump it (`pg_dump`/`mysqldump`) live, with a
  per-app hook. Low priority: the pause is at 03:30.
- **The "IP in use" check** pings the address. Devices that ignore ping pass it.
  Suggest a DHCP reservation, or an address outside the router's DHCP range (the UI says so).
- **Jellyfin without QuickSync**: the N100's iGPU isn't passed to the apps VM, so video
  conversion is CPU-only (slow for 4K). PCI passthrough of the iGPU (or Jellyfin in an LXC
  with `/dev/dri`) would fix it; the template has the `devices:` lines commented out.
- **Immich's database image is pinned by hand** in the template; check it against
  Immich's own compose file when Immich changes it (their release notes say so).
- **The Proxmox host's own hints**: everything printed on the Proxmox host must work
  as root without `sudo` (Proxmox doesn't ship it). Keep it that way in new messages.
