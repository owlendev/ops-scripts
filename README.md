# ops-scripts

Prepare fresh Ubuntu/Debian servers (AWS EC2, Oracle Cloud or any VPS) for client work: updated, hardened, with SSH/HTTP/HTTPS open and nothing else.

**Docs website:** [owlendev.github.io/ops-scripts](https://owlendev.github.io/ops-scripts/) (the same pages as `docs/`, with search).

This repo is only for **preparing** a server. Deploying the client's application is a separate step/repo.

```
fresh server ──► ./ops (terminal UI) ─┐
             └─► bootstrap.sh -c      ─┴─► updated · firewalled · SSH keys only · fail2ban · auto security updates
                                           (+ optional: modern CLI tools, Neovim/LazyVim, lazygit, lazydocker, herdr,
                                              Tailscale, nginx/HTTPS, Docker, AWS CLI, Caddy for apps,
                                              AdGuard DNS, encrypted copies elsewhere with restic,
                                              alerts on your phone)
```

**The terminal UI is the default way to use it:**

```bash
sudo ./ops
```

It gives you a guided setup with checklists, live progress, and **Audit & fix**, which finds problems and fixes each one when you press Enter. `sudo ./bootstrap.sh` and `tools/push-and-run.sh user@host` open the same UI when you give them no options.

For repeatable setups, scripts and (later) Terraform, the same modules also run **unattended**: give `bootstrap.sh` a config file (`-c client.env`) or any option, and it asks nothing. The UI can save your choices as that config file. All the logic lives in the bash scripts. The UI (written in Go, in `tui/`) only shows them and runs them.

---

## Two ways to use it

### A cloud server (EC2, Oracle Cloud, any VPS)

```bash
ssh -i ~/.ssh/client.pem ubuntu@203.0.113.10        # the server's default user
sudo apt-get install -y git
git clone https://github.com/owlendev/ops-scripts.git && cd ops-scripts
sudo ./ops                                            # Guided setup, then Audit & fix
```
Open ports 22 (your IP only) and 80/443 in the cloud firewall first.
Full steps: **[docs/getting-started.md](docs/getting-started.md)**.

### A home lab on Proxmox (AdGuard, your apps with HTTPS, Tailscale, backups)

```bash
# in the Proxmox web UI → your node → Shell (you're root there: no sudo)
apt update && apt install -y git
git clone https://github.com/owlendev/ops-scripts.git && cd ops-scripts
./ops                                                 # New machine → dns, then apps
```
Then, on the apps VM, every app is one line:
```bash
sudo ops-app deploy kontor git@github.com:you/kontor.git      # your own app from Git
sudo ops-app new jellyfin --template jellyfin && sudo ops-app up jellyfin
```
Overview: **[docs/homelab/](docs/homelab/README.md)**. First time? Follow the
**[walkthrough](docs/homelab/walkthrough.md)**: a real setup, every problem we hit, and its fix.

---

## Documentation

| | |
|---|---|
| **Servers** | |
| [Which command do I use?](docs/commands.md) | `./ops` is the dashboard; what each script under it does, where it runs, examples |
| [Getting started](docs/getting-started.md) | Prepare a server: the UI, over SSH from your laptop, unattended, launching EC2 in one command, destroying |
| [The ops terminal UI](docs/ops-ui.md) | Guided setup, Audit & fix, how `./ops` gets its binary |
| [Configuration](docs/configuration.md) | Client config files (`clients/*.env`) and every setting |
| [Modules and tools](docs/modules.md) | What each module does; the CLI and dev tools it installs |
| [Tailscale](docs/tailscale.md) | Private access to your servers; closing public SSH |
| [Alerts](docs/alerts.md) | A message to your phone when a backup, an update or the daily audit fails |
| [Security notes and audit](docs/security.md) | Read once: firewalls, Docker vs UFW, lockouts, HTTPS |
| [Secrets and keys](docs/secrets.md) | Generating passwords, app secrets, SSH and EC2 keys |
| **Home lab** | |
| [Home lab on Proxmox](docs/homelab/README.md) | How it fits together, creating machines, recipes, backups, encrypted copies elsewhere and getting it all back |
| [Apps (ops-app)](docs/homelab/apps.md) | Deploy from Git, templates, names, updates, backups, examples |
| [How ops-app and Caddy work](docs/homelab/how-it-works.md) | A request's journey, the Caddyfile, sites, the proxy network, route/unroute, certificates |
| [Walkthrough](docs/homelab/walkthrough.md) | A real setup start to finish, with every hiccup and a troubleshooting table |
| **Everything else** | |
| [Troubleshooting](docs/troubleshooting.md) | Common problems and fixes |
| [Developing ops-scripts](docs/development.md) | Repo layout, building the UI, adding a module, roadmap |
| [Fixes and ideas](docs/ideas.md) | Known problems and next steps |

