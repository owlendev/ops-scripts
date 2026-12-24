# Which command do I use?

There is **one dashboard, `./ops`**, and a few scripts underneath it. The dashboard
shows each script as a menu item, and only where it makes sense. You can also run the
scripts on their own, for automation or when you prefer a shell. The logic always
lives in the scripts. The UI only shows them and runs them.

```
./ops  (the dashboard)
 ├─ Guided setup, Run a module ──► bootstrap.sh  (runs modules/*.sh)
 ├─ Audit & fix ─────────────────► checks/audit.sh, checks/fix.sh
 ├─ Clean up disk space ─────────► checks/clean.sh
 ├─ New machine, Machines ───────► proxmox/new-machine.sh   (only on Proxmox)
 └─ Apps ────────────────────────► ops-app      (or installs app-proxy first; `ops-app` alone opens this)
```

| Command | What it is | Where `./ops` shows it | Runs on |
|---|---|---|---|
| [`./ops`](#ops-the-dashboard) | **The dashboard** (the Go UI in `tui/`) | — | any server |
| [`bootstrap.sh`](#bootstrapsh-set-up-this-machine) | Sets up the machine it's on, by running modules | Guided setup, Run a module | any server |
| [`checks/audit.sh`, `checks/fix.sh`](#checksauditsh-and-checksfixsh-check-and-repair) | Health and security report, and the fix for each problem | Audit & fix | any server |
| [`checks/clean.sh`](#checkscleansh-free-disk-space) | What takes disk space for no reason, and a safe clean-up of it | Clean up disk space | any server |
| [`proxmox/new-machine.sh`](#proxmoxnew-machinesh-create-lxcs-and-vms) | Creates LXCs and VMs from recipes and sets them up | New machine, Machines | the Proxmox host |
| [`ops-app`](#ops-app-your-apps-behind-caddy) | Deploys, updates and backs up Docker apps behind Caddy. Alone, it opens the Apps screen | Apps (offers to install it where missing) | a machine with the `app-proxy` module |
| [`ops-restic`](#ops-restic-encrypted-copies-elsewhere) | Encrypted copies of folders to a USB drive or the cloud: copy, list, restore, a restore drill | Audit & fix (copy now, restore drill) | a machine with the `restic` module |
| [`setup.sh`](#setupsh-the-fallback-menu) | A simpler whiptail menu | opens by itself when the UI can't run | any server |
| [`tools/*.sh`](#tools-run-from-your-laptop) | Copy the repo to a server, launch or destroy EC2 | — | **your laptop** |

**Rule of thumb:** on a server, type `sudo ops` (or `sudo ./ops` in the repo) and pick from the menu. Use the
commands below when you want a one-liner, a script, or the details.

---

## `./ops`: the dashboard

```bash
sudo ./ops                    # open the menu
sudo ./ops -c clients/acme.env  # start Guided setup from a saved config
sudo ops                      # the same, from any folder
```

The first `./ops` installs `/usr/local/bin/ops`, a two-line launcher for this clone, so
afterwards `sudo ops` works from anywhere (on Proxmox, just `ops`: you're root there). With
several clones, it runs the one you last started `./ops` from. It never replaces another
program called `ops`; set `OPS_NO_LAUNCHER=1` to skip it.

The menu changes with the machine:

- **Everywhere:** Guided setup, Audit & fix, Run a module, Generate a secret.
- **On a Proxmox host:** also New machine and Machines.
- **Apps** is always there. Where `app-proxy` is installed it manages your apps; where it
  isn't, it explains what that installs and offers to do it. On a Proxmox host it points to
  New machine → apps instead.

`./ops` builds or downloads its binary the first time, and again when `tui/` changes
after a `git pull`. Details: [The ops terminal UI](ops-ui.md).

## `bootstrap.sh`: set up this machine

Runs the modules in `modules/` (system update, firewall, SSH hardening, Docker,
app-proxy, AdGuard...). It's safe to re-run. With no options in a terminal it opens
`./ops` instead.

```bash
sudo ./bootstrap.sh --list                         # modules, and which are on
sudo ./bootstrap.sh -c clients/acme.env            # unattended, with a saved config
sudo ./bootstrap.sh --yes                          # unattended, the defaults
sudo ./bootstrap.sh --only firewall,ssh-hardening  # just these modules
sudo ./bootstrap.sh -c clients/acme.env --skip tailscale
```

In the UI: **Guided setup** (pick modules and settings, then run) or **Run a module**.
More: [Modules and tools](modules.md), [Configuration](configuration.md).

## `checks/audit.sh` and `checks/fix.sh`: check and repair

`audit.sh` only reads. It reports security and health problems, and names a fix for each
one that can be fixed.

```bash
sudo checks/audit.sh          # the report
sudo checks/audit.sh --json   # one JSON object per line (the UI reads this)
```

In the UI: **Audit & fix**. Press Enter on a problem to run its fix.
More: [Security notes and audit](security.md).

## `checks/clean.sh`: free disk space

Shows what takes space and what a clean-up would free, then cleans only what comes back by
itself or isn't used any more.

```bash
sudo checks/clean.sh          # the report; changes nothing (in a terminal it then asks)
sudo checks/clean.sh --yes    # clean without asking
```

| What | Cleaned? |
|---|---|
| Docker build cache unused for 7 days | yes (the rest is capped at `DOCKER_BUILD_CACHE_MAX`) |
| Docker images with no name (left over from updates) | yes |
| apt's download cache, packages nothing needs (`apt autoremove`) | yes |
| System log (journal) | yes, down to 200 MB |
| Docker volumes (databases, uploads) | **never**: unused ones are only listed |
| Docker images with a name (older versions for going back) | never |
| The biggest folders on `/` | only shown, for you to decide |

In the UI: **Clean up disk space** (the report, then it asks). The audit's disk and Docker
build-cache fixes run it too (`checks/fix.sh disk`). `ops-app` already does the Docker part
after every update. More: [Docker's storage](modules.md#dockers-storage).

## `proxmox/new-machine.sh`: create LXCs and VMs

Only on a Proxmox host. It creates a machine from a recipe in `machines/` (dns, apps...),
then copies ops-scripts inside and runs `bootstrap.sh` there.

```bash
proxmox/new-machine.sh --recipe dns --name dns --ip 192.168.1.2/24 \
     --user omar --ssh-key "ssh-ed25519 AAAA... me@laptop"
proxmox/new-machine.sh --list           # what ops made here, and how to log in
proxmox/new-machine.sh --resume 101     # finish one that stopped halfway
proxmox/new-machine.sh --refresh 101    # after git pull: new scripts in, re-run setup
proxmox/new-machine.sh --remove 101     # forget one already deleted in Proxmox (+ its AdGuard name)
proxmox/new-machine.sh --remove 101 --destroy   # delete it from Proxmox too, with its disks
proxmox/new-machine.sh --backup-job     # a nightly Proxmox backup of every machine (if none yet)
```

Options when creating one (the UI asks for them; from the shell, the required ones must be given):

| Option | Default | What |
|---|---|---|
| `--recipe` | required | Which `machines/*.env` recipe (`dns`, `apps`, `lxc`, `vm`) |
| `--name` | the recipe's name | The machine's name (its hostname) |
| `--ip` | required | Fixed address with its size, e.g. `192.168.1.2/24` (checked to be free first, also from devices that ignore ping) |
| `--gateway` / `--dns` | the bridge's gateway / the gateway | The router, and the DNS server it uses (the UI fills in the AdGuard machine when one exists) |
| `--id` | the next free one | Proxmox ID |
| `--bridge` / `--storage` | `vmbr0` / the storage with the most room | Where its network card and disk go |
| `--user` / `--ssh-key` | required | Your login user inside it, and the public key to log in with |
| `--cores` / `--memory` / `--disk` | the recipe's `PVE_*` | CPU cores, memory in MB, disk in GB |
| `--set KEY=value` | none | Any setting for it, repeatable, e.g. `--set TIMEZONE=Asia/Riyadh --set ENABLE_TAILSCALE=yes` (written into its settings file) |

`proxmox/new-machine.sh --help` prints the short version.

No `sudo` here: you're root on Proxmox. In the UI: **New machine**, and **Machines** (Enter
on one to update, finish, forget or delete it).
More: [Home lab on Proxmox](homelab/README.md).

## `ops-app`: your apps behind Caddy

Installed to `/usr/local/bin/ops-app` by the `app-proxy` module, usually on the apps VM.
Every app gets `https://<name>.<APPS_DOMAIN>`, and only Caddy publishes ports.

```bash
sudo ops-app                                         # no arguments: the Apps screen (menus for all of this)
sudo ops-app list                                    # every app, where it goes, if it runs
sudo ops-app new nextcloud --template nextcloud      # from a ready-made template
sudo ops-app deploy kontor https://github.com/me/kontor.git   # your own app from Git
sudo ops-app update kontor                           # back up, pull, rebuild, check
sudo ops-app outdated                                # what can be updated, and how (changes nothing)
sudo ops-app auto kontor on                          # update by itself when you push (off by default)
sudo ops-app upgrade nextcloud --yes                 # Nextcloud to its newest major, one at a time
sudo ops-app backup --all                            # (also runs nightly)
sudo ops-app doctor                                  # check the proxy, DNS and every app
sudo ops-app backups kontor                          # list its backups
sudo ops-app restore kontor <file> --yes             # put one back (a backup of now is made first)
sudo ops-app reload                                  # re-read Caddy's config after editing it by hand
ops-app help                                         # everything else
```

**Not installed yet?** Turn on the module and run it on that machine:

```bash
sudo ./bootstrap.sh --only docker,app-proxy
```

Apps get names under `APPS_DOMAIN` (default `home.internal`). To change it, set it in a
config file and pass `-c` (see [Configuration](configuration.md)).

Or in the UI: **Apps** → Set up (it asks for the domain). On Proxmox, the **apps** recipe
in New machine does this for you. Once installed: **Apps**, or `sudo ops-app` alone. More: [Apps (ops-app)](homelab/apps.md),
[How ops-app and Caddy work](homelab/how-it-works.md).

## `ops-restic`: encrypted copies elsewhere

Installed by the `restic` module, which also runs it nightly at `RESTIC_TIME`.

```bash
sudo ops-restic backup                                   # copy now (what runs nightly)
sudo ops-restic status                                   # how the last copy went, and the next one
sudo ops-restic snapshots                                # list the copies
sudo ops-restic restore latest /tmp/restore /srv/data/photos   # bring files back into a folder
sudo ops-restic check                                    # verify the copies are readable
sudo ops-restic test-restore                             # restore drill: bring back, verify, time, delete
sudo ops-restic restic <args>                            # any restic command, settings loaded
```

More: [Copies elsewhere](homelab/README.md#copies-elsewhere-restic).

## `setup.sh`: the fallback menu

A whiptail menu with the same modules and settings as Guided setup. `./ops` opens it by
itself when it has no UI binary and can't build or download one (no internet, an unusual
CPU). You rarely run it directly: `sudo ./setup.sh`.

On a Proxmox host it also has **Machines**: a new machine from a recipe (it asks the
recipe's questions), the list, finish, update (`--refresh`), delete or forget, and the nightly
backup job. Each runs `proxmox/new-machine.sh`, so the result is the same as from the UI.
As root on the host: `./setup.sh` (Proxmox has no `sudo`).

## `tools/`: run from your laptop

These run on **your computer**, not on the server.

```bash
tools/push-and-run.sh -i ~/.ssh/client.pem ubuntu@203.0.113.10                      # copy, open the UI there
tools/push-and-run.sh -i ~/.ssh/client.pem -c clients/acme.env ubuntu@203.0.113.10  # unattended
tools/ec2-launch.sh --name acme-web --key-name acme --key-file ~/.ssh/acme.pem --config clients/acme.env
tools/ec2-terminate.sh --name acme-web                                              # destroy it again
```

More: [Getting started](getting-started.md).
