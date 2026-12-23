# Developing ops-scripts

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
│   ├── 87-adguard.sh       # optional: AdGuard Home DNS
│   ├── 89-restic.sh        # optional: nightly encrypted copies elsewhere + ops-restic
│   └── 90-alerts.sh        # optional: a message to your phone when a nightly job or the audit fails
├── machines/               # Proxmox recipes: dns (AdGuard LXC), apps (Docker VM), lxc, vm
├── proxmox/
│   └── new-machine.sh      # creates an LXC/VM from a recipe and sets it up; updates and removes them
├── apps/
│   ├── ops-app             # the ops-app command (installed to /usr/local/bin)
│   ├── ops-restic          # the ops-restic command (installed by the restic module)
│   ├── ops-alert           # the ops-alert command (installed by the alerts module)
│   ├── proxy/              # Caddy's compose file
│   └── templates/          # ops-app new --template: basic, nextcloud
├── checks/
│   ├── audit.sh            # Read-only security/health report (--json for the UI)
│   └── fix.sh              # One fix per audit problem (the UI runs these on Enter)
├── tools/                  # Run FROM YOUR MACHINE, not on the server
│   ├── ec2-launch.sh       # Security group + instance + bootstrap
│   ├── ec2-terminate.sh    # Remove everything ec2-launch.sh created
│   ├── push-and-run.sh     # Copy repo to any server over SSH, open the UI (or bootstrap with -c)
│   └── check.sh            # The checks CI runs: syntax, shellcheck, tests, go vet
├── tests/
│   ├── new-machine.sh      # proxmox/new-machine.sh against stand-ins for pct/qm/pvesh
│   ├── ops-restic.sh       # apps/ops-restic against a stand-in restic
│   ├── ops-alert.sh        # apps/ops-alert against stand-ins for curl and the audit
│   ├── ops-app-git.sh      # ops-app update/rollback/auto on a real Git repo, stand-in docker
│   └── ops-app-upgrade.sh  # ops-app upgrade (Nextcloud) against a stand-in docker
└── examples/               # Starting points for client configs
    ├── web-server.env
    ├── docker-host.env
    └── minimal.env
```


## Building and releases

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


## Checks (CI)

`.github/workflows/checks.yml` runs on every push and pull request. Run the same before pushing:

```bash
tools/check.sh            # everything (or: scripts / go)
```

- **bash -n** and **shellcheck** (warnings and errors; settings in `.shellcheckrc`) on every script.
  CI pins shellcheck's version, so a newer one's new warnings arrive as a deliberate upgrade.
- **`tests/*.sh`**: `new-machine.sh` runs `proxmox/new-machine.sh` with stand-ins for Proxmox's
  commands (`pct`, `qm`, `pvesh`, `pveam`) in a temporary folder, and checks that creating,
  listing, linking AdGuard names, the second DNS server, `/dev/net/tun`, and removing machines
  do what they should; `ops-restic.sh` checks the copy command's folders, excludes,
  retention and USB-drive safety; `ops-app-upgrade.sh` runs `ops-app upgrade` with a stand-in
  `docker` and checks Nextcloud goes one major version at a time, with a backup before each;
  `ops-app-git.sh` updates, breaks and rolls back an app from a real Git repository, by hand and
  automatically; `ops-alert.sh` checks what is sent, and what must not be. Add a check there when you change those scripts.
- **gofmt** and **go vet** for the UI.

## The docs website

The pages in `docs/` (plus this README as the home page) are published to
[owlendev.github.io/ops-scripts](https://owlendev.github.io/ops-scripts/) with MkDocs Material.
`.github/workflows/docs.yml` rebuilds and publishes the site on every push to main that
changes `docs/`, `README.md` or `mkdocs.yml`. One-time setup: **Settings → Pages → Source:
GitHub Actions**.

- **A new page:** add it under `docs/`, then to `nav:` in `mkdocs.yml` and to the README's docs table.
- **Links:** use relative links between pages (`modules.md`, `homelab/apps.md#how-it-works`),
  so they work on GitHub and on the site. The build is strict: a broken link or anchor fails it.
- **Preview locally:**

  ```bash
  python3 -m venv .venv && .venv/bin/pip install -r tools/docs-requirements.txt
  PATH=.venv/bin:$PATH tools/docs-site.sh serve    # http://127.0.0.1:8000
  ```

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


## Roadmap

**Known fixes and next steps for the home lab parts: [ideas.md](ideas.md).**

Ideas for when this outgrows bash:

- **Terraform** for launching and destroying (instance, security group, EIP, DNS records, IAM role). Keep this repo for server preparation: Terraform can run `push-and-run.sh` from a `local-exec`, or clone the repo in `user_data`.
- **SSM Session Manager** instead of public SSH. Attach the `AmazonSSMManagedInstanceCore` role, close port 22 completely, and connect with `aws ssm start-session`.
- **Golden AMI with Packer**: run `bootstrap.sh` once into an AMI, so new client servers boot already hardened in seconds.
- **Ansible**, once you manage many long-lived client servers and need to push config changes to all of them and detect drift.
- **Monitoring module**: node_exporter or the CloudWatch agent, plus log shipping.
- **Backups module**: EBS snapshot lifecycle policy (Data Lifecycle Manager) per client.
