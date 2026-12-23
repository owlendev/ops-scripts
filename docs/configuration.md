# Configuration

## Client configs

`config/default.env` has every setting with a safe default. **Don't edit it for a client.** Copy an example and change only what that client needs:

```bash
cp examples/web-server.env clients/acme.env
```

```bash
# clients/acme.env
HOSTNAME_FQDN=web1.acme.com
TIMEZONE=Asia/Riyadh
ENABLE_NGINX=yes
CERTBOT_DOMAINS="acme.com www.acme.com"
CERTBOT_EMAIL=it@acme.com
SSH_ALLOW_FROM=203.0.113.4/32
```

Precedence: **config file > environment variables > defaults**.

`clients/` and `*.pem` are in `.gitignore`. Keep client configs and keys out of git, or in a separate private repo.

| Example | Use for |
|---|---|
| `examples/web-server.env` | A website on nginx with Let's Encrypt HTTPS |
| `examples/docker-host.env` | Apps in Docker containers, nginx in front, AWS CLI for ECR |
| `examples/minimal.env` | Hardened base only, no web ports |
| `machines/*.env` | Home lab recipes for Proxmox (`dns`, `apps`, `lxc`, `vm`); see [Home lab on Proxmox](homelab/README.md) |


## Configuration reference

All variables are in `config/default.env`. The main ones:

| Variable | Default | Notes |
|---|---|---|
| `ENABLE_<MODULE>` | see above | `yes` / `no` per module |
| `LOG_FILE` | `/var/log/ops-bootstrap.log` | Where `bootstrap.sh` writes its log |
| `RUN_AUDIT` | `yes` | Run `checks/audit.sh` at the end of `bootstrap.sh` |
| `ADMIN_USER` | `ubuntu` | Your login user (`admin` on Debian AMIs) |
| `TIMEZONE` | `UTC` | e.g. `Asia/Riyadh` |
| `HOSTNAME_FQDN` | empty | e.g. `web1.acme.com` |
| `BASE_PACKAGES` | curl, git, vim, htop, tmux, jq, dig, mtr… | apt packages the `base-tools` module installs (the full list is in `config/default.env`); add yours with `EXTRA_PACKAGES` instead of replacing it |
| `EXTRA_PACKAGES` | empty | Space-separated extra apt packages |
| `CLI_TOOLS` | 19 tools | apt package names for `cli-tools` |
| `CLI_SHELL_INTEGRATION` | `yes` | `ll`/`lt` aliases, `z`, fzf key bindings |
| `DEV_TOOLS` | `git lazygit neovim` | Items for `dev-tools` |
| `GIT_USER_NAME` / `GIT_USER_EMAIL` | empty | git identity for `ADMIN_USER` |
| `TAILSCALE_AUTHKEY` | empty | `tskey-auth-…` to join automatically. **Secret**: pass it at run time, don't commit it |
| `TAILSCALE_HOSTNAME` | empty | Name in your tailnet (default: system hostname) |
| `TAILSCALE_SSH` | `no` | Enable Tailscale SSH |
| `TAILSCALE_TAGS` | empty | e.g. `tag:server` (must exist in your tailnet policy) |
| `TAILSCALE_SSH_ONLY` | `no` | Close public SSH once Tailscale is connected |
| `SWAP_SIZE` | `auto` | `auto`, `0`, `1G`, `4G`… |
| `FIREWALL_ALLOW_HTTP` / `_HTTPS` | `yes` | |
| `FIREWALL_EXTRA_PORTS` | empty | e.g. `"8080/tcp 51820/udp"` |
| `FAIL2BAN_BANTIME` / `FAIL2BAN_FINDTIME` / `FAIL2BAN_MAXRETRY` | `1h` / `10m` / `5` | fail2ban bans an address for `BANTIME` after `MAXRETRY` failed SSH logins within `FINDTIME` |
| `SSH_PORT` | `22` | See [changing the SSH port](security.md#changing-the-ssh-port) |
| `SSH_ALLOW_FROM` | empty | Limit SSH in UFW to a CIDR |
| `SSH_ALLOW_USERS` | empty | sshd `AllowUsers` |
| `SSH_ALLOW_TCP_FORWARDING` | `yes` | Needed for `ssh -L` tunnels to databases |
| `AUTO_UPDATES_REBOOT` | `no` | Let unattended-upgrades reboot at `AUTO_UPDATES_REBOOT_TIME` |
| `REBOOT_IF_REQUIRED` | `no` | Reboot at the end of bootstrap if a kernel update needs it |
| `DOCKER_ADD_ADMIN_TO_GROUP` | `yes` | Put `ADMIN_USER` in the `docker` group (docker without sudo; that's root-equivalent) |
| `INSTALL_CERTBOT` | `yes` | With the `nginx` module: install certbot for Let's Encrypt certificates |
| `CERTBOT_DOMAINS` / `CERTBOT_EMAIL` | empty | Request a Let's Encrypt cert (DNS must already point to the server) |
| `TAILSCALE_ADVERTISE_ROUTES` | empty | Subnet router: LAN addresses tailnet devices may reach, e.g. `"192.168.1.50/32 192.168.1.2/32"` |
| `TAILSCALE_SPLIT_DNS` | empty | Split DNS for the tailnet: `domain=server` pairs, e.g. `"home.internal=192.168.1.2"` (several servers: `=192.168.1.2,192.168.1.3`) |
| `TAILSCALE_OAUTH_CLIENT_ID` / `TAILSCALE_OAUTH_CLIENT_SECRET` | empty | An OAuth client: the module turns off key expiry for the server, approves the routes above and sets the split DNS itself. Doesn't expire. The secret (`tskey-client-…`) is a **secret**: give it at run time. See [Tailscale](tailscale.md#2-add-a-server) |
| `TAILSCALE_API_KEY` | empty | The same with an API key instead. A **secret** that expires (1–90 days) |
| `APPS_DOMAIN` | `home.internal` | Apps get `https://<name>.<this>` |
| `APPS_DIR` | `/srv/apps` | One folder per app |
| `PROXY_TLS` | `internal` | `internal` (Caddy's CA, trust once per device) or `cloudflare` (real certificates) |
| `PROXY_CF_API_TOKEN` / `PROXY_ACME_EMAIL` | empty | For `cloudflare` only. The token is a **secret** |
| `PROXY_ALLOW_FROM` | `private_ranges 100.64.0.0/10` | Who Caddy answers (LAN + Tailscale); others get 403 |
| `PROXY_SUBNET` | `172.30.0.0/24` | Subnet of the `proxy` network; change if it clashes with your LAN |
| `APPS_BACKUP` / `APPS_BACKUP_TIME` | `yes` / `03:30` | Nightly backup of every app (data volumes + `.env`) and Caddy's CA |
| `APPS_BACKUP_KEEP` / `APPS_BACKUP_DIR` | `4` / `/srv/backups` | How many to keep per app (older ones are deleted), and where |
| `APPS_AUTO_EVERY` | `10min` | How often to look for new code, for apps that [update by themselves](homelab/apps.md#update-by-itself-when-you-push) (none until you turn it on) |
| `ADGUARD_REWRITES` | empty | Local names, e.g. `"*.home.internal=192.168.1.50"` |
| `ADGUARD_USER` / `ADGUARD_PASSWORD` | `admin` / generated | Web UI login. The password is a **secret**; generated ones go to `/root/adguard-admin.txt` (root-only). It stays there on purpose: re-runs log in to AdGuard's API with it to change local names (AdGuard has no API tokens), and a second DNS server reads it |
| `ADGUARD_UPSTREAMS` | empty | Upstream DNS servers (default: AdGuard's Quad9 over HTTPS) |
| `ADGUARD_IPV6` | empty (`auto` in the `dns` recipe) | A fixed IPv6 address for the router's IPv6 DNS setting, which the ISP's prefix can't change: `auto` = `fd53::53` (`fd53::54` on a second AdGuard that copies the first), or a private address of your own (`fc00::/7`); empty/`off` = none. The machine announces its `/64` with radvd (as no one's router) so devices can reach it; on Proxmox, the machine's firewall then allows that (`radv`) |
| `ADGUARD_SYNC_FROM` | empty | Makes this a **second DNS server**: the first AdGuard's address. Its settings are copied here every 10 minutes (adguardhome-sync). `off` stops copying |
| `ADGUARD_SYNC_USER` / `ADGUARD_SYNC_PASSWORD` | `admin` / empty | The first AdGuard's login. Empty password = the same as `ADGUARD_PASSWORD`; it's kept after the first run. A **secret** |
| `RESTIC_REPOSITORY` | empty | Where the `restic` module copies to: `/mnt/usb/restic` (a mounted drive), `b2:bucket:path`, `s3:…`, `sftp:user@host:/path`, `rclone:remote:path` |
| `RESTIC_PASSWORD` | generated | Encrypts the copies. Generated ones are in `/etc/ops-restic/password`: **save it elsewhere**, without it the copies can't be read. A **secret** |
| `RESTIC_PATHS` / `RESTIC_EXCLUDE` | `/srv/data /srv/backups` / empty | What to copy, and what to leave out |
| `RESTIC_TIME` / `RESTIC_KEEP` | `04:30` / `--keep-daily 7 --keep-weekly 4 --keep-monthly 6` | When (after the app backups), and which old copies stay |
| `RESTIC_ENV` | empty | Cloud login, e.g. `"B2_ACCOUNT_ID=… B2_ACCOUNT_KEY=…"`. Kept after the first run. A **secret** |
| `ALERTS_URL` | empty | Where the `alerts` module sends messages: an ntfy topic, e.g. `https://ntfy.sh/<long random name>`. On ntfy.sh, whoever knows the name can read it. See [Alerts](alerts.md) |
| `ALERTS_TOKEN` | empty | An ntfy access token (`tk_…`), for a topic that needs a login. Kept after the first run. A **secret** |
| `ALERTS_AUDIT_TIME` | `08:00` | When the daily audit runs; it sends only what newly fails. `off` = only failed nightly jobs |
