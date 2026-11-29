# ops-scripts

Prepare fresh Ubuntu/Debian servers (AWS EC2, Oracle Cloud or any VPS) for client work: updated, hardened, with SSH/HTTP/HTTPS open and nothing else.

This repo is only for **preparing** a server. Deploying the client's application is a separate step/repo.

```
fresh server ──► ./ops (terminal UI) ─┐
             └─► bootstrap.sh -c      ─┴─► updated · firewalled · SSH keys only · fail2ban · auto security updates
                                           (+ optional: modern CLI tools, Neovim/LazyVim, lazygit, lazydocker, herdr,
                                              Tailscale, nginx/HTTPS, Docker, AWS CLI)
```

**The terminal UI is the default way to use it:**

```bash
sudo ./ops
```

It gives you a guided setup with checklists, live progress, and **Audit & fix**, which finds problems and fixes each one when you press Enter. `sudo ./bootstrap.sh` and `tools/push-and-run.sh user@host` open the same UI when you give them no options.

For repeatable setups, scripts and (later) Terraform, the same modules also run **unattended**: give `bootstrap.sh` a config file (`-c client.env`) or any option, and it asks nothing. The UI can save your choices as that config file. All the logic lives in the bash scripts. The UI (written in Go, in `tui/`) only shows them and runs them.

---

## Contents

- [Getting started](#getting-started)
- [The ops terminal UI](#the-ops-terminal-ui)
  - [Audit & fix](#audit--fix)
  - [How ./ops gets the UI](#how-ops-gets-the-ui)
  - [Building and releases](#building-and-releases)
- [Layout](#layout)
- [Other ways to run it](#other-ways-to-run-it)
  - [A. From your laptop over SSH](#a-from-your-laptop-over-ssh)
  - [B. Unattended, with a config file](#b-unattended-with-a-config-file)
  - [C. Launch + prepare a new EC2 instance in one command](#c-launch--prepare-a-new-ec2-instance-in-one-command)
- [Client configs](#client-configs)
- [Modules](#modules)
- [Tools installed](#tools-installed)
- [Tailscale](#tailscale)
- [Home lab on Proxmox](#home-lab-on-proxmox)
- [Configuration reference](#configuration-reference)
- [Audit](#audit)
- [Destroying an instance](#destroying-an-instance)
- [Important notes (read once)](#important-notes-read-once)
- [Generating secrets and keys](#generating-secrets-and-keys)
- [Adding a module](#adding-a-module)
- [Troubleshooting](#troubleshooting)
- [Roadmap](#roadmap)

---

## Getting started

**Supported servers:** Ubuntu 22.04 / 24.04 LTS (main target) and Debian 12, on amd64 or arm64. That covers AWS EC2 (including Graviton), Oracle Cloud (including Ampere), Lightsail, DigitalOcean and so on. Tested on Ubuntu 24.04.

**1. Create the server** in your cloud console. Open these ports in the cloud firewall (the AWS security group or OCI security list): **22** from your IP only, and **80/443** if it will serve a website. Then download its SSH key. See [EC2 key pairs](#ec2-key-pairs) if you need a key.

**2. SSH in** as the default user. That's `ubuntu` on Ubuntu images (AWS and Oracle Cloud alike) and `admin` on Debian:

```bash
ssh -i ~/.ssh/client.pem ubuntu@203.0.113.10
```

**3. Get the repo and start the UI:**

```bash
sudo apt-get install -y git        # if git is missing
git clone https://github.com/owlendev/ops-scripts.git && cd ops-scripts
sudo ./ops
```

The first start downloads the UI (about 5 MB, [checksum-verified](#how-ops-gets-the-ui)). After that it starts instantly.

**4. In the UI:**

1. **Guided setup**: the defaults are already ticked (updates, firewall, SSH keys only, fail2ban, auto updates…). Tick extras like Docker, nginx, Tailscale or dev tools, check the settings, then **Run**. Save the choices as a config file if you'll want the same setup again.
2. **Audit & fix**: confirm everything is green. Press Enter on anything that isn't.

> **Keep your SSH session open** while SSH hardening runs, and test a **new** login in a second terminal before you close it. The module protects you from lockouts (it refuses to disable passwords if no SSH key is installed), but a second window is the safety net.

**Later:** `cd ops-scripts && git pull && sudo ./ops`. The pull updates the scripts. The UI binary stays as it is until you delete `bin/`, and then `./ops` fetches the latest release.

---

## The ops terminal UI

```
 ops  web1                                        Ubuntu 24.04 LTS · 10.0.0.13 · arm64
──────────────────────────────────────────────────────────────────────────────────────
  What do you want to do?

 ┃ Guided setup
    Pick modules, tools and settings, then run them

   Audit & fix
    Check security and health, then fix problems with Enter

   Run a module
    Run a single module on its own

   Generate a secret
    App secrets, database passwords, SSH key help
```

| Screen | What it does |
|---|---|
| **Guided setup** | Modules checklist (defaults pre-ticked), then CLI tools and dev tools checklists, then settings, but only those for the modules you picked. Values are checked as you type: user exists, valid timezone, port 1–65535… Ends with a review, an optional **save as config file**, and **Run now**. |
| **Audit & fix** | Scans the server and lists every check. Problems have a **[fix]** you apply with **Enter**. [More below.](#audit--fix) |
| **Run a module** | Run one module on its own, e.g. just `tailscale` or `nginx`. |
| **Generate a secret** | App/JWT secrets, DB passwords, URL-safe and typeable passwords, made with Go's `crypto/rand`. Press **c** to copy to *your* clipboard, even over SSH (needs a terminal with OSC 52 support: kitty, Ghostty, WezTerm, iTerm2, Windows Terminal…). |

While modules or fixes run you see live output and a ✓/✗ per module. Scroll with the arrow keys or PgUp/PgDn, and press **Ctrl-C** to cancel.

| Key | Where | Does |
|---|---|---|
| ↑/↓, Enter | everywhere | move, choose |
| Esc | everywhere | back |
| Space / x | checklists | tick or untick |
| a / p / r | Audit & fix | fix all safe / problems only / re-scan |
| c | Generate a secret | copy to your clipboard |
| Ctrl-C | while running | cancel |
| q | home | quit |

Ways to start it (they all open the same UI):

```bash
sudo ./ops                               # the main command
sudo ./ops -c clients/acme.env           # start from a client config (its choices pre-ticked)
sudo ./bootstrap.sh                      # no options = UI
tools/push-and-run.sh -i key.pem ubuntu@host      # from your laptop: copy the repo, open the UI there
```

### Audit & fix

```
  Audit & fix   ✓ 9 pass  ! 2 warn  ✗ 3 fail
  ✓ Fixed 4 issue(s). Verified by a fresh scan.

  SSH
 ┃ ✗ Password login enabled  [fix]
   ! X11 forwarding enabled  [fix]
  NETWORK
   ! rpcbind listens on port 111 (only needed for NFS)  [fix]
  ╭──────────────────────────────────────────────────────────────────╮
  │ ✗ Password login enabled                                         │
  │ Fix: Apply SSH hardening: keys only, no root login               │
  │ Risk: careful (asks before running)   Enter to fix               │
  ╰──────────────────────────────────────────────────────────────────╯
```

- **Enter** on a problem shows exactly what will run (`checks/fix.sh <fix>`). **Enter** again applies it, **Esc** cancels.
- After a fix, the server is **scanned again automatically** and you're told whether it's really fixed. If it isn't, the fix's output stays on screen so you can see why.
- **a** applies all **safe** fixes in one go: updates, auto-updates, fail2ban, NTP, disk cleanup… "Careful" fixes are never included in that, so you apply those one by one: SSH, firewall, reboot, opening a port, locking accounts. They show a warning first.
- **p** shows problems only, **r** re-scans.
- Some problems have no automatic fix, for example an unexpected UID-0 account, which could mean a compromise. Those show **[how]** with manual instructions.

The fixes are plain bash in `checks/fix.sh`, so they work without the UI too:

```bash
sudo checks/fix.sh --list
sudo checks/fix.sh rpcbind
sudo checks/fix.sh docker-allow 443/udp
```

The plain `checks/audit.sh` report prints the matching `fix:` command under every problem.

### How ./ops gets the UI

The UI is one static binary per CPU, `bin/ops-linux-amd64` or `bin/ops-linux-arm64`, with nothing to install. `bin/` is git-ignored, so on a fresh clone `./ops` gets the binary like this:

1. **Already in `bin/`**: it uses it. `tools/push-and-run.sh` copies your laptop's `bin/` along, so binaries you built there are used as they are.
2. **Go installed**: it builds the binary from `tui/`.
3. **Otherwise**: it downloads the binary from the [latest GitHub release](https://github.com/owlendev/ops-scripts/releases) and checks it against the release's `checksums.txt`. If the checksum doesn't match, the binary isn't installed.
4. **None of that works** (no internet, an unusual CPU): it opens `setup.sh` instead. That's a simpler whiptail menu with the same modules and settings, and it needs nothing extra.

To update the UI, delete `bin/` and run `./ops` again.

Using your own fork? Point the download at it: `sudo OPS_RELEASE_REPO=you/ops-scripts ./ops`.

### Building and releases

```bash
tui/build.sh          # builds bin/ops-linux-amd64 and bin/ops-linux-arm64 (needs Go 1.24+)
```

`tools/push-and-run.sh` copies `bin/` to the server too, so building on your laptop before pushing is enough.

**Releases are automatic.** Every push to `main` that changes `tui/` runs `.github/workflows/release.yml`. It builds both architectures and publishes a GitHub release with `checksums.txt`, and `./ops` on a server downloads from the latest one. The version is the last tag with the patch number bumped: the first is `v0.1.0`, then `v0.1.1`, `v0.1.2`, and so on.

- Pushes that only change scripts or docs don't make a release. The binary runs the scripts from your clone, so it doesn't need rebuilding.
- **Minor or major version:** put `#minor` or `#major` anywhere in a commit message, e.g. `git commit -m "Add backup module #minor"`. Any commit since the last release counts, and `#major` wins over `#minor`.

  | Last release | No marker | `#minor` | `#major` |
  |---|---|---|---|
  | `v0.1.4` | `v0.1.5` | `v0.2.0` | `v1.0.0` |

  You can also push a tag yourself (`git tag v0.2.0 && git push origin v0.2.0`). Later automatic releases continue from it.
- **Release without a code change:** in GitHub, go to **Actions → release → Run workflow**.

The UI uses Charm's [Bubble Tea](https://github.com/charmbracelet/bubbletea), [huh](https://github.com/charmbracelet/huh) and [Lip Gloss](https://github.com/charmbracelet/lipgloss). Each screen is one file in `tui/`: `audit.go`, `setup.go`, `run.go`, `pages.go`. To add a check with a fix, add a `check` line in `checks/audit.sh` and a case in `checks/fix.sh`. The UI picks it up automatically.

---

## Layout

```
ops-scripts/
├── ops                     # START HERE: the terminal UI (run ON the server: sudo ./ops)
├── bootstrap.sh            # Unattended runner: the enabled modules in order (no options = opens the UI)
├── setup.sh                # Fallback menu (whiptail); ./ops opens it when the UI binary can't be had
├── tui/                    # Source of the ops terminal UI (Go)
├── bin/                    # Built ops binaries (git-ignored; tui/build.sh or GitHub releases)
├── config/
│   └── default.env         # All settings and their defaults
├── lib/
│   └── common.sh           # Shared helpers (logging, apt, config loading)
├── modules/                # One job per script, run in numeric order, safe to re-run
│   ├── 10-system-update.sh
│   ├── 20-base-tools.sh
│   ├── 22-cli-tools.sh     # ripgrep, fd, fzf, bat, eza, btop...
│   ├── 25-swap.sh
│   ├── 30-firewall.sh
│   ├── 40-ssh-hardening.sh
│   ├── 45-fail2ban.sh
│   ├── 50-auto-updates.sh
│   ├── 55-kernel-hardening.sh
│   ├── 60-dev-tools.sh     # optional: git setup, lazygit, lazydocker, Neovim, LazyVim, herdr
│   ├── 65-tailscale.sh     # optional: private VPN access, Tailscale SSH
│   ├── 70-docker.sh        # optional
│   ├── 75-aws-cli.sh       # optional
│   ├── 80-nginx.sh         # optional (+ certbot / HTTPS)
│   ├── 85-app-proxy.sh     # optional: Caddy for all Docker apps + ops-app
│   └── 87-adguard.sh       # optional: AdGuard Home DNS
├── machines/               # Proxmox recipes: dns (AdGuard LXC), apps (Docker VM), lxc, vm
├── proxmox/
│   └── new-machine.sh      # creates an LXC/VM from a recipe and sets it up (the UI's "New machine")
├── apps/
│   ├── ops-app             # the ops-app command (installed to /usr/local/bin)
│   ├── proxy/              # Caddy's compose file
│   └── templates/          # ops-app new --template: basic, nextcloud
├── checks/
│   ├── audit.sh            # Read-only security/health report (--json for the UI)
│   └── fix.sh              # One fix per audit problem (the UI runs these on Enter)
├── tools/                  # Run FROM YOUR MACHINE, not on the server
│   ├── ec2-launch.sh       # Security group + instance + bootstrap
│   ├── ec2-terminate.sh    # Remove everything ec2-launch.sh created
│   └── push-and-run.sh     # Copy repo to any server over SSH, open the UI (or bootstrap with -c)
└── examples/               # Starting points for client configs
    ├── web-server.env
    ├── docker-host.env
    └── minimal.env
```

---

## Other ways to run it

[Getting started](#getting-started) (SSH in, `sudo ./ops`) covers most cases. These are for when you'd rather not clone on the server, or want no questions asked.

### A. From your laptop over SSH

This works for any server you can reach over SSH. It copies the repo (including the `bin/` you built locally) to `/opt/ops-scripts` and opens the UI there:

```bash
tools/push-and-run.sh -i ~/.ssh/acme.pem ubuntu@203.0.113.10
```

Add a client config to run it **unattended** instead, or add `-u` to open the UI with that config pre-filled:

```bash
tools/push-and-run.sh -i ~/.ssh/acme.pem -c clients/acme.env ubuntu@203.0.113.10      # unattended
tools/push-and-run.sh -i ~/.ssh/acme.pem -c clients/acme.env -u ubuntu@203.0.113.10   # UI, pre-filled
tools/push-and-run.sh -i key.pem ubuntu@host -- --only nginx                          # options for bootstrap.sh
```

### B. Unattended, with a config file

On the server, any option makes `bootstrap.sh` run without the UI:

```bash
sudo ./bootstrap.sh -c clients/acme.env            # run all modules enabled in the config
sudo ./bootstrap.sh --yes                          # run the defaults, no config, no UI
sudo ./bootstrap.sh --list                         # show modules and whether they're enabled
sudo ./bootstrap.sh --only firewall,ssh-hardening  # run just these (ignores ENABLE_* flags)
sudo ./bootstrap.sh --skip swap                    # run enabled modules except these
sudo ./modules/80-nginx.sh                         # run one module by itself
sudo SSH_PORT=2222 ./bootstrap.sh --only ssh-hardening   # override a setting from the environment
```

When it isn't run from a terminal (cron, cloud-init, CI), `bootstrap.sh` never opens the UI, even with no options.

Everything is logged to `/var/log/ops-bootstrap.log`.

### C. Launch + prepare a new EC2 instance in one command

Requirements on your machine: [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html) configured (`aws configure` or `AWS_PROFILE`), and an EC2 key pair with its `.pem` file.

```bash
# 1. Make a config for the client (clients/ is git-ignored)
mkdir -p clients
cp examples/web-server.env clients/acme.env
vim clients/acme.env

# 2. Launch and prepare
tools/ec2-launch.sh \
  --name acme-web \
  --key-name acme \
  --key-file ~/.ssh/acme.pem \
  --config clients/acme.env \
  --type t3.small \
  --region me-south-1 \
  --eip
```

This will:

1. Create a security group `acme-web-sg`: SSH only from **your current IP**, HTTP/HTTPS from anywhere.
2. Launch the latest official Ubuntu 24.04 AMI, with an encrypted gp3 disk and IMDSv2 required.
3. (`--eip`) Attach an Elastic IP so the IP doesn't change on stop/start. You need this for DNS.
4. Wait for SSH and for cloud-init to finish, then run `bootstrap.sh` with your config. You'll see the output live. Without `--config`, it opens the UI on the new instance instead.
5. Print the SSH command and the destroy command.

Use `--no-bootstrap` to only launch. Run `tools/ec2-launch.sh --help` for all options.

---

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
| `machines/*.env` | Home lab recipes for Proxmox (`dns`, `apps`, `lxc`, `vm`); see [Home lab on Proxmox](#home-lab-on-proxmox) |

---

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
| `tailscale` | off | Tailscale from its official repo, UFW rules for the tailnet, optional auto-login, Tailscale SSH, and closing public SSH (see [Tailscale](#tailscale)) |
| `docker` | off | Docker Engine + compose/buildx plugins from Docker's repo, log rotation, admin user in `docker` group |
| `aws-cli` | off | AWS CLI v2 |
| `nginx` | off | nginx with version hidden, `snippets/security-headers.conf`, certbot. Requests a certificate if `CERTBOT_DOMAINS` is set |
| `app-proxy` | off | Caddy in front of all Docker apps at `https://<name>.$APPS_DOMAIN`, the shared `proxy` network, and the `ops-app` command (see [Home lab on Proxmox](#home-lab-on-proxmox)). Needs `docker`; not together with `nginx` |
| `adguard` | off | AdGuard Home DNS, set up without the wizard, with `ADGUARD_REWRITES` for local names. Best on its own small LXC |

---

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

---

## Tailscale

[Tailscale](https://tailscale.com) puts your laptop, phone and servers on a private network (a "tailnet"). Every device gets a stable private IP (`100.x.y.z`) and a name like `acme-web`. That lets you:

- SSH into servers **without exposing port 22 to the internet**
- reach private things (databases, admin panels, Grafana) without opening ports
- keep working when your own IP changes, with no security group edits

The free Personal plan is enough to start.

### 1. One-time: your own devices

1. Sign up at [login.tailscale.com](https://login.tailscale.com).
2. Install Tailscale on your laptop (and phone) and log in: [tailscale.com/download](https://tailscale.com/download).

### 2. Add a server

**Option A: log in by hand.** No key needed, which suits a one-off server.

Tick `tailscale` in the menu (or set `ENABLE_TAILSCALE=yes`) and run the setup. Then on the server:

```bash
sudo tailscale up --ssh --hostname=acme-web
# It prints a login URL. Open it on your laptop and approve the server.
```

**Option B: join automatically with an auth key.** No browser step.

1. In the admin console: **Settings → Keys → Generate auth key**. For servers, tick **Pre-approved**, and tick **Reusable** if you'll use it for several servers. Optionally add a tag.
2. Pass the key **at run time** so it never lands in a file:

   ```bash
   sudo TAILSCALE_AUTHKEY=tskey-auth-xxxx ./bootstrap.sh -c clients/acme.env
   ```

   Or paste it into the menu: **Settings → TAILSCALE_AUTHKEY**. It's hidden while you type and is never written to saved config files.

**After adding a server**, in the admin console open **Machines → … → Disable key expiry** for it. Otherwise it drops off the tailnet after 180 days and needs a new login.

### 3. Use it

From your laptop (Tailscale running):

```bash
ssh ubuntu@acme-web            # by name (MagicDNS), or
ssh ubuntu@100.101.102.103     # by Tailscale IP
```

On the server:

```bash
tailscale status     # devices in your tailnet and whether they're online
tailscale ip -4      # this server's Tailscale IP
tailscale ping laptop
tailscale netcheck   # connectivity details (direct vs relayed)
```

The audit also reports whether Tailscale is connected.

### Tailscale SSH (optional)

With `TAILSCALE_SSH=yes` (or `tailscale up --ssh`), Tailscale handles SSH that arrives over the tailnet. It checks **your Tailscale identity** instead of an SSH key, and the tailnet's access policy decides who may log in as which user. Normal sshd with keys keeps working alongside it.

Your tailnet's default policy may ask you to re-authenticate in the browser now and then ("check mode"). You can change that in the admin console under **Access controls**.

### Close public SSH (optional, recommended once it works)

When you can reliably SSH over Tailscale, you can stop exposing SSH to the internet entirely:

1. **Test first:** `ssh ubuntu@acme-web` from your laptop over Tailscale.
2. Set `TAILSCALE_SSH_ONLY=yes` and run `sudo ./bootstrap.sh -c clients/acme.env --only firewall`. This removes the public SSH rules from UFW. Your current session stays connected.
3. In the **EC2 security group**, delete the SSH (22) inbound rule. Port 22 is now closed to the internet; HTTP/HTTPS stay public.

Safety: the firewall only closes public SSH **while Tailscale is connected**. If Tailscale is logged out or stopped when the firewall module runs, public SSH stays open and you get a warning. If you ever get locked out anyway, use the AWS console: **EC2 Instance Connect** (only if the security group still allows it) or the **EC2 Serial Console**.

### Notes

- **No security group change needed** to *use* Tailscale. It connects outbound. Optionally allow inbound **UDP 41641** in the security group so devices connect directly instead of through a relay, which is faster. UFW already allows it.
- **Private services:** bind a database or admin panel to the Tailscale IP or `127.0.0.1`, never `0.0.0.0`. Then it's reachable only over the tailnet, e.g. `psql -h acme-web`.
- **Per-client separation:** one tailnet with tags (`tag:acme`) and access rules is usually enough. A separate tailnet per client is cleaner if the client will own it later.
- **Remove a server:** `sudo tailscale logout`, then delete it under **Machines** in the admin console.

---

## Home lab on Proxmox

Run Kontor, Nextcloud and anything else on Proxmox, each at its own name with HTTPS, for your network only. Later you can reach them from anywhere through Tailscale. `./ops` on the Proxmox host creates the machines for you from *recipes*, and explains each step as it goes.

**First time?** [docs/homelab-walkthrough.md](docs/homelab-walkthrough.md) is the full story of a real setup (router, AdGuard, Kontor, Tailscale, the second disk, the apps), with every problem we hit and its fix, and a "when something breaks" table.

```
Proxmox
├── LXC "dns"   192.168.1.2    AdGuard Home: ad blocking + *.home.internal -> 192.168.1.50
└── VM  "apps"  192.168.1.50   Docker
      ├── caddy       the ONLY container with ports (80, 443); picks the app by name
      ├── kontor      ┐ on the shared "proxy" network, no ports of their own,
      ├── nextcloud   │ so apps can never clash over a port
      │    └── db, redis   (private to Nextcloud: Caddy and other apps can't see them)
      └── ...         ┘
```

**How a request flows:** your laptop asks AdGuard for `nextcloud.home.internal` and gets `192.168.1.50`. The browser connects to port 443 there, and Caddy reads the name and forwards the request to the `nextcloud` container. Every app uses the same port 443; only the name differs.

**Certificates:** Caddy runs its own small certificate authority and gives every app a certificate automatically. You install Caddy's root certificate **once per device**, and every app (now and later) shows a padlock. If you'd rather install nothing, buy a domain on Cloudflare and set `PROXY_TLS=cloudflare`: Caddy then gets real Let's Encrypt certificates through Cloudflare's DNS. Nothing is exposed to the internet either way.

**Security, by default:** Caddy answers only the LAN and the tailnet (`PROXY_ALLOW_FROM`); anyone else gets 403, even if a port is forwarded by mistake. Apps publish no ports. Databases sit on each app's private network. Caddy runs read-only with no Linux capabilities except binding ports 80/443. Proxmox's web UI and SSH are never port-forwarded.

### 1. Run ops on the Proxmox host

Everything is created from the Proxmox host itself. In the Proxmox web UI → your node → **Shell** (or `ssh root@<proxmox>`):

```bash
apt install -y git
git clone https://github.com/owlendev/ops-scripts.git && cd ops-scripts
./ops
```

On a Proxmox host, the menu starts with **New machine** and **Machines**. (**Guided setup** there changes the Proxmox host itself, which you usually don't want.)

### 2. Create the machines

**New machine** lists *recipes*: what kind of machine each is and what runs on it. Move through them to read what each one does, then press Enter on one. It asks a few questions (name, a free fixed IP, your login user and SSH key, the recipe's own settings) and shows every step before anything is created. Then it:

1. checks the plan: the ID, name and IP are free, and the storage and bridge exist;
2. downloads Debian once (a container template, or Debian's cloud image for VMs, checksum verified);
3. creates the LXC (unprivileged) or VM (cloud-init);
4. starts it and waits until it's online;
5. creates your login user with your SSH key and sudo;
6. copies ops-scripts into it (`/opt/ops-scripts`) with its settings (`clients/<name>.env`);
7. runs the recipe's modules inside it, each one explaining itself;
8. links things up: when the apps VM and the AdGuard machine both exist, `*.home.internal` points at the apps VM.

Make them in this order:

1. **`dns`** (LXC): AdGuard Home. Give it a fixed IP like `192.168.1.2`. Afterwards, set your **router's** DHCP DNS server to that IP.
2. **`apps`** (VM): Docker + Caddy + `ops-app`. Give it a fixed IP like `192.168.1.50`. Its DNS server defaults to the AdGuard machine.
3. On each device: open `http://ca.home.internal` and install the certificate (or run `ops-app ca` on the VM for the steps).
4. On the VM: `ops-app doctor` checks Caddy, DNS, and every app.

**When a step fails**, it prints **why** and **How to fix**, and the machine is kept. Fix the cause, then open **New machine → finish <name>** (or run `proxmox/new-machine.sh --resume <id>`). That re-runs the remaining steps, and anything already done is quick. **Machines** lists what exists, how to log in, and anything unfinished.

**Newer ops-scripts for a machine you already made:** on the Proxmox host, `cd /root/ops-scripts && git pull`, then `proxmox/new-machine.sh --refresh <id>`. It copies the new version in and re-runs the machine's setup. The settings file inside the machine (`/opt/ops-scripts/clients/<name>.env`) is kept, so changes you made there (like turning on Tailscale) stay.

**Without the UI**, the same works from the shell:

```bash
proxmox/new-machine.sh --recipe dns --name dns --ip 192.168.1.2/24 \
     --user omar --ssh-key "$(cat ~/.ssh/id_ed25519.pub)"
proxmox/new-machine.sh --list
```

### Recipes: more machines later

A recipe is one file in `machines/`, with the same settings as any config file plus a header the UI reads:

```bash
# Uptime monitor: watches your apps and sends alerts (small LXC)     ← line 1: the summary in the list
# What it is and why, in a few lines...                              ← shown when it's highlighted
#
# ask: TIMEZONE | Timezone | e.g. UTC, Asia/Riyadh                    ← a question in the UI
# ask: SOME_TOKEN | API token | where to get it | secret               ← secret: never saved to files
# next: Open http://{ip}:3001/                                        ← shown when it's done ({ip} {id} {name} {user})
PVE_KIND=lxc          # lxc or vm
PVE_CORES=1
PVE_MEMORY=1024       # MB
PVE_DISK=8            # GB
ENABLE_DOCKER=yes     # any modules and settings, exactly like a client config
```

It comes with `dns`, `apps`, `lxc` (a plain hardened container) and `vm` (a plain hardened VM). Copy one to make yours; it appears in **New machine** right away. A recipe also works on a machine you made by hand: `sudo ./bootstrap.sh -c machines/dns.env`.

**LXC or VM?** Use an LXC for single services that don't need Docker (AdGuard, a database, a small daemon): they're light and start in seconds. Use a VM for Docker, VPNs, or anything that needs its own kernel. Inside an LXC, the modules adjust themselves: swap and kernel-wide settings belong to the Proxmox host and are skipped, and if UFW can't run, you get a warning pointing to the Proxmox firewall instead.

### 3. Add apps

All apps live in `/srv/apps/<name>/`. You never pick ports or edit Caddy's config. On the VM, `sudo /opt/ops-scripts/ops` → **Apps** does all of this from the menu.

#### Your own website or SaaS, from Git (Kontor, or anything with a Dockerfile + compose file)

```bash
sudo ops-app deploy kontor git@github.com:owlendev/Kontor.git
```

One command, safe to re-run. It:

1. **gets the code**. For a private repo (SSH URL), it makes a read-only **deploy key** for that one repo, prints it, and says where to add it (GitHub/GitLab/Gitea → repo → Settings → Deploy keys). Add it, then run the same command again.
2. **makes `.env` from `.env.example`** (root-only, never committed):
   - hostname and URL settings (`*_HOSTNAME`, `*_DOMAIN`, `*ALLOWED_HOSTS*`, `APP_URL`, `BASE_URL`...) get `https://<name>.home.internal`, replacing `localhost`;
   - empty internal secrets (`SECRET_KEY`, `*_PASSWORD`, `JWT_SECRET`...) get random values;
   - keys from other services (`SMTP_*`, `STRIPE_*`, `AWS_*`...) are left for you, and every setting still empty is listed with its comment from `.env.example`;
   - compose profiles that only add the app's own front door (Kontor's `tailscale`/`caddy`/`cloudflare`) are turned off, since the shared Caddy does that job.
3. **puts it behind Caddy**: picks the web service and joins it to the proxy network. It also warns about published ports.
4. **builds and starts it**, and finds the port (compose file, then Dockerfile `EXPOSE`).
5. **checks it answers** at `https://<name>.home.internal`. If not, it shows the last log lines and what to try.

Then, for its whole life:

```bash
sudo ops-app update kontor      # backs up, pulls, rebuilds, checks it answers; says how to undo if not
sudo ops-app rollback kontor    # back to the version before the last update
sudo ops-app env kontor         # its settings (secrets hidden), and what's still empty
sudo ops-app backup kontor      # now (nightly backups run on their own, see below)
sudo ops-app backups            # list them
sudo ops-app restore kontor <file> --yes   # makes a backup of now first, so it can be undone
```

**Backups:** every night (`APPS_BACKUP_TIME`, default 03:30), each app is stopped for a few seconds while its data volumes and its files that aren't in Git (`.env`, data folders) are copied to `/srv/backups/<app>/`. Caddy's certificate authority is included too. The newest 7 are kept. They hold secrets, so they're root-only. Proxmox backups of the VM give you the off-site copy. Kontor's own encrypted backups (Settings → Backups) stay your main backup for Kontor; these are a second layer that covers every app the same way.

#### Ready-made apps and images

```bash
# Nextcloud, from a ready-made template (Postgres + Redis + cron, passwords generated)
ops-app new nextcloud --template nextcloud
ops-app up nextcloud                  # https://nextcloud.home.internal (admin password: /srv/apps/nextcloud/.env)

# Media and tools: big files go on the data disk (/srv/data, a second disk if you add one)
ops-app new jellyfin --template jellyfin          # videos: /srv/data/media/{movies,shows,music}
ops-app new immich --template immich              # photos: /srv/data/photos (database on the system disk)
ops-app new pdf --template stirling-pdf           # PDF tools (nothing stored)
ops-app new kavita --template kavita              # books and comics: /srv/data/books
ops-app new audiobooks --template audiobookshelf  # /srv/data/audiobooks, /srv/data/podcasts
# then: ops-app up <name>. Nextcloud's files also go to /srv/data/nextcloud.
# Media files on /srv/data are NOT in the nightly app backup (too big): give that disk its own.

# A dashboard that lists every app by itself (your own extra tiles: config/my-services.yaml)
ops-app new dash --template homepage
ops-app up dash                       # https://dash.home.internal

# Any image
ops-app new uptime --image louislam/uptime-kuma:1 --port 3001

# Things outside Docker get names too
ops-app route proxmox https://192.168.1.10:8006 --insecure
ops-app route adguard 192.168.1.2:80

ops-app list                          # every name, where it goes, and whether it runs
```

`adopt` works for any existing compose project: it adds a small `compose.proxy.yml` (joins the service to the proxy network under the app's name) and lists it in `COMPOSE_FILE` in the project's `.env`. Your own compose files stay untouched. It also warns when a service still publishes ports, which you can then remove.

Every route change is checked with `caddy validate` first. If Caddy rejects it, the change is undone and the running config is never broken.

### 4. Later: Tailscale (from anywhere)

You don't need Kontor's own Tailscale container for this. Run Tailscale **once, on the apps VM**, and let it share the two LAN addresses:

1. On the apps VM, in `/opt/ops-scripts/clients/apps.env`: `ENABLE_TAILSCALE=yes`, and `TAILSCALE_ADVERTISE_ROUTES` with the apps VM and DNS box addresses (e.g. `"192.168.1.50/32 192.168.1.2/32"`). Then `sudo /opt/ops-scripts/bootstrap.sh -c /opt/ops-scripts/clients/apps.env --only firewall,tailscale`.
2. Tailscale admin console → **Machines** → the VM → **Edit route settings** → approve both routes, and **Disable key expiry**.
3. **DNS** → **Add nameserver** → Custom → `192.168.1.2` → **Restrict to domain** `home.internal`.
4. On your phone, install Tailscale and the root certificate. `https://kontor.home.internal` now works away from home too, with the same name and certificate as on the LAN.

Caddy already allows Tailscale addresses (`100.64.0.0/10`), so there's nothing to change there.

### Backups

Proxmox → **Datacenter → Backup**: back up both machines nightly. Everything lives in the VM: app folders in `/srv/apps`, data in Docker volumes, and Caddy's CA in the `proxy_caddy-data` volume. Keep backups private: the CA's private key is in them.

---

## Configuration reference

All variables are in `config/default.env`. The main ones:

| Variable | Default | Notes |
|---|---|---|
| `ENABLE_<MODULE>` | see above | `yes` / `no` per module |
| `ADMIN_USER` | `ubuntu` | Your login user (`admin` on Debian AMIs) |
| `TIMEZONE` | `UTC` | e.g. `Asia/Riyadh` |
| `HOSTNAME_FQDN` | empty | e.g. `web1.acme.com` |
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
| `SSH_PORT` | `22` | See [changing the SSH port](#changing-the-ssh-port) |
| `SSH_ALLOW_FROM` | empty | Limit SSH in UFW to a CIDR |
| `SSH_ALLOW_USERS` | empty | sshd `AllowUsers` |
| `SSH_ALLOW_TCP_FORWARDING` | `yes` | Needed for `ssh -L` tunnels to databases |
| `AUTO_UPDATES_REBOOT` | `no` | Let unattended-upgrades reboot at `AUTO_UPDATES_REBOOT_TIME` |
| `REBOOT_IF_REQUIRED` | `no` | Reboot at the end of bootstrap if a kernel update needs it |
| `CERTBOT_DOMAINS` / `CERTBOT_EMAIL` | empty | Request a Let's Encrypt cert (DNS must already point to the server) |
| `TAILSCALE_ADVERTISE_ROUTES` | empty | Subnet router: LAN addresses tailnet devices may reach, e.g. `"192.168.1.50/32 192.168.1.2/32"` |
| `APPS_DOMAIN` | `home.internal` | Apps get `https://<name>.<this>` |
| `APPS_DIR` | `/srv/apps` | One folder per app |
| `PROXY_TLS` | `internal` | `internal` (Caddy's CA, trust once per device) or `cloudflare` (real certificates) |
| `PROXY_CF_API_TOKEN` / `PROXY_ACME_EMAIL` | empty | For `cloudflare` only. The token is a **secret** |
| `PROXY_ALLOW_FROM` | `private_ranges 100.64.0.0/10` | Who Caddy answers (LAN + Tailscale); others get 403 |
| `PROXY_SUBNET` | `172.30.0.0/24` | Subnet of the `proxy` network; change if it clashes with your LAN |
| `APPS_BACKUP` / `APPS_BACKUP_TIME` | `yes` / `03:30` | Nightly backup of every app (data volumes + `.env`) and Caddy's CA |
| `APPS_BACKUP_KEEP` / `APPS_BACKUP_DIR` | `7` / `/srv/backups` | How many to keep per app, and where |
| `ADGUARD_REWRITES` | empty | Local names, e.g. `"*.home.internal=192.168.1.50"` |
| `ADGUARD_USER` / `ADGUARD_PASSWORD` | `admin` / generated | Web UI login. The password is a **secret**; generated ones go to `/root/adguard-admin.txt` |
| `ADGUARD_UPSTREAMS` | empty | Upstream DNS servers (default: AdGuard's Quad9 over HTTPS) |

---

## Audit

`checks/audit.sh` is read-only. It reports PASS / WARN / FAIL for:

- pending (security) updates, reboot required, unattended upgrades, clock sync, disk usage
- effective sshd settings (root login, password login, X11)
- extra UID-0 accounts and accounts with empty passwords
- UFW status and rules, fail2ban status and current bans
- every port listening on a non-localhost address, with the process name, and rpcbind (port 111) exposed
- Docker containers publishing ports that UFW doesn't allow (Docker bypasses UFW). Ports UFW allows anyway, like 80/443 on a reverse proxy, are fine.
- nginx version hiding
- whether Tailscale is connected
- whether IMDSv2 is enforced (on EC2)

Every problem that can be fixed automatically comes with a fix. Apply it from **Audit & fix** in `./ops` with Enter, or by hand with the `sudo checks/fix.sh …` command printed under it. See [Audit & fix](#audit--fix).

It runs automatically at the end of `bootstrap.sh`. Run it any time:

```bash
sudo /opt/ops-scripts/checks/audit.sh
```

It exits with code `1` if anything FAILs, so you can use it in scripts and CI.

---

## Destroying an instance

```bash
tools/ec2-terminate.sh --name acme-web
```

This lists everything tagged `Name=acme-web` and `ManagedBy=ops-scripts` (the instance and its disk, the Elastic IP, and the `acme-web-sg` security group). It asks you to type the name to confirm, then deletes them. Add `--yes` to skip the prompt. It never touches resources it didn't create.

---

## Important notes (read once)

### The EC2 security group is the real firewall

AWS drops traffic at the **security group** before it reaches the server. UFW is a second layer. If a port isn't open in the security group, opening it in UFW does nothing. `ec2-launch.sh` sets up the security group to match the defaults. If you change ports, change both.

### Docker bypasses UFW

`docker run -p 8080:80` (or `ports:` in compose) adds iptables rules that skip UFW, so the port is public even if UFW says deny. Do this instead:

- publish on localhost only: `127.0.0.1:8080:80`, and put nginx in front, **or**
- rely on the security group to block the port.

The audit warns about containers published on `0.0.0.0`.

### Don't lock yourself out

- `ssh-hardening` stops if `ADMIN_USER` has no key in `~/.ssh/authorized_keys`.
- Restarting sshd doesn't drop your current session. **Always test a new SSH session before closing the old one** after SSH changes.
- If you're locked out of an EC2 instance, use **EC2 Serial Console** or **SSM Session Manager**, or detach the volume and fix it from another instance.

### Changing the SSH port

Port changes are supported, but they give little real security when you already use keys only and restrict the security group to your IP. If you set `SSH_PORT=2222`:

1. The firewall module allows both the old and new port, so you can't get cut off.
2. sshd moves to 2222. This works with Ubuntu 24.04 socket activation.
3. Open 2222 in the security group (`ec2-launch.sh` does this for you), connect with `ssh -p 2222 …`, then remove the old port 22 rules from UFW (`sudo ufw delete limit 22/tcp`) and from the security group.

### HTTPS

Certificates need DNS pointing at the server first. Typical flow:

1. Bootstrap with `ENABLE_NGINX=yes` and `CERTBOT_DOMAINS` empty.
2. Point the client's DNS A records at the Elastic IP.
3. Set `CERTBOT_DOMAINS` / `CERTBOT_EMAIL` and run `sudo ./bootstrap.sh -c client.env --only nginx`, or simply `sudo certbot --nginx -d acme.com -d www.acme.com`.

Renewal is automatic (`certbot.timer`).

In your site's `server {}` block, add `include snippets/security-headers.conf;`.

---

## Generating secrets and keys

Use `openssl` for app secrets and passwords. It's installed on Ubuntu, Debian and macOS by default. **Generate a new value per client and per environment. Never reuse one.**

### Quick reference

| Need | Command | Output |
|---|---|---|
| App secret / JWT secret / API key | `openssl rand -hex 32` | 64 chars, `0-9a-f` |
| Database password | `openssl rand -hex 24` | 48 chars, safe everywhere |
| Shorter secret (base64) | `openssl rand -base64 32` | 44 chars, contains `+ / =` |
| URL-safe secret | `openssl rand -base64 32 \| tr '+/' '-_' \| tr -d '='` | 43 chars, `A-Z a-z 0-9 - _` |
| Human-typeable password | `openssl rand -base64 18 \| tr -d '+/='` | ~24 letters/digits |
| SSH / EC2 key pair | `ssh-keygen -t ed25519 -f ~/.ssh/acme-ec2 -C acme-ec2` | see [EC2 key pairs](#ec2-key-pairs) |

`32` is the number of random **bytes**. 32 bytes (256 bits) is plenty for any secret, and 24 bytes is plenty for a password.

### Which format?

- **Database passwords → hex.** Characters like `+ / = @ :` break connection strings such as `postgres://user:PASS@host/db` and some `.env` parsers. Hex has none of them.
- **Secrets that go in URLs or headers → URL-safe base64 or hex.**
- **Anything else → either.** Hex is the safe default if you're not sure.

### Framework-specific

Some frameworks have their own generator in a specific format. Use theirs:

```bash
php artisan key:generate                       # Laravel APP_KEY
python3 -c "import secrets; print(secrets.token_urlsafe(50))"   # Django SECRET_KEY, Flask
bin/rails secret                               # Rails SECRET_KEY_BASE
node -e "console.log(require('crypto').randomBytes(32).toString('hex'))"  # Node
```

### Write straight into a `.env` file

This keeps the value off your screen. Commands typed in full go into shell history, but these generate the value inside the command, so only the command is saved, not the secret:

```bash
echo "APP_SECRET=$(openssl rand -hex 32)"  >> .env
echo "DB_PASSWORD=$(openssl rand -hex 24)" >> .env
chmod 600 .env
```

### EC2 key pairs

You have two options. **Option B is better**, because the private key is created on your machine and never passes through AWS.

**Option A: create it in the AWS console**

EC2 → Key Pairs → Create key pair → type **ED25519**, format **.pem** → it downloads once. AWS does not keep a copy, so if you lose the file you can't download it again.

```bash
mv ~/Downloads/acme-ec2.pem ~/.ssh/
chmod 400 ~/.ssh/acme-ec2.pem        # ssh refuses keys that other users can read
```

**Option B: generate locally and import the public key (recommended)**

```bash
ssh-keygen -t ed25519 -f ~/.ssh/acme-ec2 -C "acme-ec2"
# creates ~/.ssh/acme-ec2 (private, keep it) and ~/.ssh/acme-ec2.pub (public, safe to share)
```

Then import the `.pub` file:

- **Console:** EC2 → Key Pairs → Actions → **Import key pair** → paste the contents of `~/.ssh/acme-ec2.pub`
- **or CLI:** `aws ec2 import-key-pair --key-name acme-ec2 --public-key-material fileb://~/.ssh/acme-ec2.pub`

When you launch an instance, choose that key pair. Connect with:

```bash
ssh -i ~/.ssh/acme-ec2 ubuntu@<ip>
```

**Tips**

- **One key per client.** If one key leaks, only that client is exposed, and you can drop a client cleanly when the work ends.
- **Use a passphrase** when `ssh-keygen` asks. Add the key once with `ssh-add ~/.ssh/acme-ec2` so you don't have to type the passphrase on every connection.
- Key pairs are **per region**. Import the same `.pub` file into each region you use.
- **Save typing** with `~/.ssh/config`:

  ```
  Host acme-web
      HostName 203.0.113.10
      User ubuntu
      IdentityFile ~/.ssh/acme-ec2
      # Port 2222    # if you changed SSH_PORT
  ```

  Then just `ssh acme-web`.

- **Add another person's (or another of your) keys to a running server.** The EC2 key pair is only installed at launch, so append the extra key yourself:

  ```bash
  echo "ssh-ed25519 AAAA... colleague@laptop" >> ~/.ssh/authorized_keys
  ```

  Remove that line to revoke their access.
- **Lost the key?** In the AWS console, select the instance → **Connect** → **EC2 Instance Connect**. It pushes a temporary key, so it works even with password login disabled, but the security group must allow SSH from AWS's Instance Connect IP range. Once you're in, add a new public key to `~/.ssh/authorized_keys`.
- **Back up private keys** in your password manager (1Password and Bitwarden both store SSH keys).

### nginx basic auth (password-protect a staging site)

```bash
sudo apt install apache2-utils
sudo htpasswd -c /etc/nginx/.htpasswd clientname   # prompts for the password
```

### Where to keep them

- **Never in git.** Not in this repo and not in the app repo. Commit a `.env.example` with empty values instead.
- **On the server:** in the app's `.env` with `chmod 600`, owned by the user that runs the app.
- **Your copy:** a password manager (1Password, Bitwarden), with one vault or folder per client.
- **Later, on AWS:** SSM Parameter Store (SecureString, free tier) or Secrets Manager. The app reads them using the instance's IAM role, so no secret files live on the server.

If a secret leaks (committed to git, pasted in chat, sent by email), **rotate it**. Deleting the commit isn't enough.

---

## Adding a module

1. Create `modules/NN-my-thing.sh`. The number sets the order.
2. Start it like the other modules:

   ```bash
   #!/usr/bin/env bash
   # Short summary, max ~60 chars (shown in the UI and setup.sh checklists).
   # More detail on the following lines if needed.
   set -euo pipefail
   # shellcheck source=../lib/common.sh
   . "$(dirname "$0")/../lib/common.sh"
   require_root; require_supported_os; load_config

   pkg_installed thing || { apt_get update; apt_install thing; }
   ok "thing installed"
   ```

3. Add `: "${ENABLE_MY_THING:=no}"` (and any settings) to `config/default.env`. The variable name is `ENABLE_` plus the file name without the number, in upper case with `-` → `_`.
4. Make it **idempotent**: check before changing, and use `write_if_changed` for config files.
5. `chmod +x` it and run `shellcheck -x modules/NN-my-thing.sh`.

When something fails, say what to do about it: `die_fix "what went wrong" "how to fix it"` stops the module, and `warn ...; hint "how to fix"` reports a problem without stopping (end with `exit 3` for "finished with problems"). The UI highlights **How to fix** lines, and `bootstrap.sh` adds a re-run command. Use `in_container` to adjust for LXCs.

Helpers in `lib/common.sh`: `info` `ok` `warn` `die` `die_fix` `hint` `in_container` `section`, `is_true`, `apt_get` / `apt_install` (wait for the dpkg lock, never prompt), `pkg_installed`, `user_exists`, `user_home`, `current_ssh_ports`, `write_if_changed`.

---

## Troubleshooting

| Problem | Fix |
|---|---|
| `Could not get lock /var/lib/dpkg/lock` | Shouldn't happen (apt waits up to 10 min). On first boot, unattended-upgrades may be running; wait and re-run |
| Module failed halfway | Fix the cause and re-run `bootstrap.sh`. Finished modules are skipped quickly |
| A tool is missing after install | Run **Audit & fix**: the **Tools** section says why each tool failed, and Enter reinstalls it. See [Did every tool install?](#did-every-tool-install-checks-reasons-and-fixes) |
| certbot failed | DNS not pointing to the server yet, or port 80 closed in the security group |
| Can't reach the site on port 80/443 | Check the security group first, then `sudo ufw status`, then `sudo ss -tlnp` |
| `ec2-launch.sh`: SSH never comes up | Your IP changed since the security group was created. Update the SSH rule or pass `--ssh-cidr` |
| Full log | `/var/log/ops-bootstrap.log` |

---

## Roadmap

**Known fixes and next steps for the home lab parts: [docs/ideas.md](docs/ideas.md).**

Ideas for when this outgrows bash:

- **Terraform** for launching and destroying (instance, security group, EIP, DNS records, IAM role). Keep this repo for server preparation: Terraform can run `push-and-run.sh` from a `local-exec`, or clone the repo in `user_data`.
- **SSM Session Manager** instead of public SSH. Attach the `AmazonSSMManagedInstanceCore` role, close port 22 completely, and connect with `aws ssm start-session`.
- **Golden AMI with Packer**: run `bootstrap.sh` once into an AMI, so new client servers boot already hardened in seconds.
- **Ansible**, once you manage many long-lived client servers and need to push config changes to all of them and detect drift.
- **Monitoring module**: node_exporter or the CloudWatch agent, plus log shipping.
- **Backups module**: EBS snapshot lifecycle policy (Data Lifecycle Manager) per client.
