# Modules and tools

## Modules

They run in numeric order. All of them are **idempotent**, so re-running only changes what is missing or different.

| Module | Default | What it does |
|---|---|---|
| `system-update` | on | `apt update` + `dist-upgrade`, autoremove, timezone, NTP, optional hostname |
| `base-tools` | on | curl, wget, git, vim, htop, tmux, jq, unzip, rsync, dnsutils (`dig`), net-tools, traceroute, mtr, tcpdump, netcat, nmap, whois… |
| `cli-tools` | on | Modern CLI tools (see [Tools installed](#tools-installed)), `fd`/`bat` names, and shell helpers (`ll`, `z`, fzf Ctrl-R) |
| `swap` | on | 2G swap file when RAM < 4G (stops t3.micro/small builds being OOM-killed) |
| `firewall` | on | UFW: deny inbound, allow SSH (rate limited), 80, 443 and any extra ports |
| `ssh-hardening` | on | Key-only login, no root login, MaxAuthTries 3, idle timeout, no X11/agent forwarding, optional port/AllowUsers. **Refuses to run if the admin user has no SSH key** |
| `fail2ban` | on | Bans IPs after 5 failed SSH logins in 10 min, for 1 hour |
| `auto-updates` | on | unattended-upgrades for daily security updates (auto reboot off by default) |
| `kernel-hardening` | on | sysctl: SYN cookies, no ICMP redirects/source routing, log martians, restrict dmesg/kernel pointers |
| `dev-tools` | off | git setup, lazygit, lazydocker, latest Neovim, LazyVim, herdr, all for `ADMIN_USER` (see [Tools installed](#tools-installed)) |
| `tailscale` | off | Tailscale from its official repo, UFW rules for the tailnet, optional auto-login, Tailscale SSH, and closing public SSH (see [Tailscale](tailscale.md)) |
| `docker` | off | Docker Engine + compose/buildx plugins from Docker's repo, admin user in `docker` group, and storage kept in check: log limits and a build-cache cap (see [Docker's storage](#dockers-storage)) |
| `aws-cli` | off | AWS CLI v2 |
| `nginx` | off | nginx with version hidden, `snippets/security-headers.conf`, certbot. Requests a certificate if `CERTBOT_DOMAINS` is set |
| `app-proxy` | off | Caddy in front of all Docker apps at `https://<name>.$APPS_DOMAIN`, the shared `proxy` network, and the `ops-app` command (see [Home lab on Proxmox](homelab/README.md)). Needs `docker`; not together with `nginx` |
| `adguard` | off | AdGuard Home DNS, set up without the wizard, with `ADGUARD_REWRITES` for local names. Best on its own small LXC. With `ADGUARD_SYNC_FROM`, a second DNS server that copies the first one's settings. With `ADGUARD_IPV6`, a fixed IPv6 address (`fd53::53`) for the router's IPv6 DNS setting, announced with radvd |
| `restic` | off | Nightly **encrypted copy** of `RESTIC_PATHS` (default `/srv/data` and the app backups) to `RESTIC_REPOSITORY`: a USB drive or a cloud bucket, with restic. Adds `ops-restic` (backup, snapshots, restore, check, status). See [Copies elsewhere](homelab/README.md#copies-elsewhere-restic) |

---

## Docker's storage

Docker keeps things you no longer need: the build cache (pieces of every image built on
the server) and the image of the previous version after each update. On a server that
builds its apps, that can fill the disk (38 GB of build cache on one of them). Three things
keep it in check:

1. **A cap, set by the `docker` module.** It merges into `/etc/docker/daemon.json`:
   - `builder.gc.defaultMaxUsedSpace` = `DOCKER_BUILD_CACHE_MAX` (10GB): Docker trims the
     build cache above that by itself.
   - Log limits for json-file logs (`max-size` 10m, 3 files), if there are none.
   - On a new file only, `live-restore`, so restarting Docker leaves containers running.

   Every other setting in the file stays. The old file is backed up first
   (`daemon.json.bak-<date>`), the new one is checked with `dockerd --validate`, and
   if the check fails the old one stays. A cap or GC `policy` you set yourself is left
   alone. Docker restarts only if the file changed: right away when that stops nothing
   (live-restore on, or no containers), otherwise it asks in a terminal, and from setup
   or the UI it only says how. Safe to re-run; without Docker it does nothing.

   `defaultKeepStorage` (the older name you'll see in guides) is **not** a cap on current
   Docker: it now means `defaultReservedSpace`, the amount Docker always keeps. If a
   server has only that, the module adds `defaultMaxUsedSpace` next to it.
2. **A clean-up after every update.** `ops-app update`, `deploy`, `pull` and `upgrade` (and
   automatic updates) remove build cache unused for 7 days and images with no name, and
   say how much that freed. Nothing runs on a timer.
3. **[`checks/clean.sh`](commands.md#checkscleansh-free-disk-space)**, any time, by hand or
   from **Clean up disk space** in `./ops`. The audit warns when the build cache is well
   over its cap (1.5×), when there's no cap, or when container logs have no limits.

Never cleaned automatically: **volumes** (databases, uploads), images that still have a
name (an older version you might go back to), and nothing is deleted by hand in
`/var/lib/docker`.

## Tools installed

### `cli-tools` (apt, on by default)

The list is in `CLI_TOOLS`, or tick them in the menu. A tool your OS version doesn't package is skipped with a warning instead of failing. Ubuntu 22.04 lacks `eza`, `tealdeer` and `git-delta`, and Debian 12 lacks `eza` and `git-delta`.

| Tool | Command | What for |
|---|---|---|
| ripgrep | `rg` | Very fast grep: `rg "error" /var/log` |
| fd-find | `fd` | Simple fast find: `fd nginx /etc` |
| fzf | `fzf` | Fuzzy finder: **Ctrl-R** history, **Ctrl-T** files, **Alt-C** cd |
| bat | `bat` | `cat` with syntax highlighting |
| eza | `ll`, `lt` | Modern `ls` with git status, plus a tree view |
| zoxide | `z` | `z nginx` jumps to `/etc/nginx` once you've visited it |
| btop | `btop` | CPU / memory / disk / network monitor |
| ncdu | `ncdu /` | What's filling the disk |
| duf | `duf` | Disk usage overview |
| tealdeer | `tldr tar` | Short practical examples (run `tldr --update` once) |
| git-delta | (automatic) | Readable `git diff`. Set as git's pager by `dev-tools` |
| httpie | `http` | Friendly curl for APIs: `http GET api.example.com/health` |
| iftop / nethogs | `iftop`, `nethogs` | Bandwidth per connection / per process |
| iotop-c | `iotop-c` | Disk I/O per process |
| sysstat | `sar`, `iostat` | Performance history |
| strace | `strace` | Trace what a process is doing |
| lnav | `lnav /var/log/nginx/` | Log viewer with search and filters |
| plocate | `locate` | Instant file-name search |

The shell helpers (`CLI_SHELL_INTEGRATION=yes`) live in `/etc/ops-shell.sh` and are loaded from the end of `~/.bashrc` (for `ADMIN_USER`, root and new users). They take effect in **new** shells.

### `dev-tools` (off by default)

Pick items in `DEV_TOOLS`, or tick them in the menu. `git`, `lazygit` and `neovim` are ticked by default; `lazydocker`, `lazyvim` and `herdr` are in the list but you tick them yourself. Binaries come from the projects' **official GitHub releases**, and each download is checked against the SHA-256 checksum published with the release. Re-running only updates a tool when there's a newer release.

| Item | What you get |
|---|---|
| `git` | git + git-lfs. For `ADMIN_USER`: `init.defaultBranch main`, `push.autoSetupRemote`, `fetch.prune`, delta as pager, and your `GIT_USER_NAME` / `GIT_USER_EMAIL` |
| `lazygit` | [lazygit](https://github.com/jesseduffield/lazygit), a terminal UI for git, in `/usr/local/bin` |
| `lazydocker` | [lazydocker](https://github.com/jesseduffield/lazydocker), a terminal UI for Docker: containers, logs, stats, restart/remove. Needs the `docker` module; run it with `sudo lazydocker` (or as a user in the `docker` group) |
| `neovim` | Latest [Neovim](https://github.com/neovim/neovim) in `/opt/nvim` (apt's version is too old for LazyVim) |
| `lazyvim` | [LazyVim](https://www.lazyvim.org) starter config in `~/.config/nvim` for `ADMIN_USER`, plugins pre-installed. Also adds Neovim, tree-sitter CLI, a C compiler, ripgrep, fd and fzf. **An existing `~/.config/nvim` is never overwritten.** Use a [Nerd Font](https://www.nerdfonts.com) in *your* terminal app to see icons |
| `herdr` | [herdr](https://github.com/herdrdev/herdr), a terminal multiplexer for coding agents. Sessions keep running after you disconnect, and you reattach over SSH. Start it with `herdr` |

If the GitHub API rate-limits you (60 requests per hour per IP), set `GITHUB_TOKEN`: `sudo GITHUB_TOKEN=ghp_… ./bootstrap.sh --only dev-tools`.

### Did every tool install? (checks, reasons and fixes)

Each CLI and dev tool installs **on its own**, so one failure doesn't stop the others. After installing, each dev tool is **run as `ADMIN_USER` in a login shell**, the way you'd use it, to prove it works. A summary ends the module:

```
Dev tools: each one checked by running it as ubuntu
OK   git         2.43.0
OK   lazygit     0.66.3
FAIL herdr       GitHub API rate limit reached (60 requests/hour per IP)
                 why: Wait up to an hour, or add a GitHub token: sudo GITHUB_TOKEN=<token> …/checks/fix.sh tool herdr
                 fix: sudo …/checks/fix.sh tool herdr
```

When some tools fail, the module finishes with problems and `bootstrap.sh` **carries on** with the next modules. It lists them in the summary and exits with code 3.

Results are saved in `/var/lib/ops-scripts/tools.tsv`. The audit re-checks them every time in a **Tools** section, so you also see tools that broke later, for example one that was deleted. In the UI, press **Enter** on one to reinstall it, and the re-scan confirms it works. Without the UI:

```bash
sudo checks/fix.sh tool herdr lazygit     # reinstall these and check them again
```

| Reason shown | What to do |
|---|---|
| GitHub API rate limit reached | Wait up to an hour, or retry with `sudo GITHUB_TOKEN=<token> checks/fix.sh tool <name>`. A [fine-grained token](https://github.com/settings/personal-access-tokens) with no permissions is enough |
| Couldn't download (no internet, DNS…) | `curl -sI https://github.com \| head -1` shows whether the server can reach GitHub |
| Failed its checksum check | Usually a one-off. Retry |
| No build for this CPU | That release has no build for your architecture. Untick the tool |
| Not packaged for this OS version | apt doesn't have it on this Ubuntu/Debian version. Remove it from `CLI_TOOLS` |
| Package manager busy or interrupted | `sudo dpkg --configure -a`, then retry |
| Disk full | `sudo checks/fix.sh disk`, then retry |
| Missing (not installed, or removed since) | Retry |
| Installed, but not in the user's PATH | Open a new SSH session. `echo $PATH` must include `/usr/local/bin` |
| Interrupted before it finished | Retry and let it finish. LazyVim's plugin install takes a few minutes |
