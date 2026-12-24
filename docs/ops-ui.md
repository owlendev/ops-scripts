# The ops terminal UI

```
 ops  web1                                        Ubuntu 24.04 LTS · 10.0.0.13 · arm64
──────────────────────────────────────────────────────────────────────────────────────
  What do you want to do?

 ┃ Guided setup
    Pick modules, tools and settings, then run them

   Audit & fix
    Check security and health, then fix problems with Enter

   Clean up disk space
    What takes space for no reason (Docker cache, old images, logs), then clean it

   Run a module
    Run a single module on its own

   Generate a secret
    App secrets, database passwords, SSH key help
```

| Screen | What it does |
|---|---|
| **Guided setup** | Modules checklist (defaults pre-ticked), then CLI tools and dev tools checklists, then settings, but only those for the modules you picked. Values are checked as you type: user exists, valid timezone, port 1–65535… Ends with a review, an optional **save as config file**, and **Run now**. |
| **Audit & fix** | Scans the server and lists every check. Problems have a **[fix]** you apply with **Enter**. [More below.](#audit--fix) |
| **Clean up disk space** | Shows what takes space (Docker build cache and images with no name, apt cache, unused packages, the system log, the biggest folders), then asks before cleaning. Never Docker volumes or named images. Same as [`checks/clean.sh`](commands.md#checkscleansh-free-disk-space). |
| **Run a module** | Run one module on its own, e.g. just `tailscale` or `nginx`. |
| **Apps** | Everything `ops-app` does, from menus: your apps, add one (template or any image), deploy from Git, update, roll back, start/stop/restart, logs, settings, remove; names for things outside Docker; back up and restore; check everything; trust the certificates. Where apps aren't set up yet, it explains what that installs and does it (`bootstrap.sh --only docker,app-proxy`). On a Proxmox host it points to New machine → apps instead. |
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
sudo ops                                 # the same from any folder (installed by the first ./ops)
sudo ./ops -c clients/acme.env           # start from a client config (its choices pre-ticked)
sudo ./bootstrap.sh                      # no options = UI
sudo ops-app                             # no options = the UI's Apps screen (where app-proxy is installed)
sudo ./ops --page apps                   # the same, from the repo
tools/push-and-run.sh -i key.pem ubuntu@host      # from your laptop: copy the repo, open the UI there
```

## Audit & fix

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
sudo checks/fix.sh adguard-rewrites     # put back the local names ops-scripts set in AdGuard
```

The plain `checks/audit.sh` report prints the matching `fix:` command under every problem.

## How ./ops gets the UI

The UI is one static binary per CPU, `bin/ops-linux-amd64` or `bin/ops-linux-arm64`, with nothing to install. `bin/` is git-ignored, so on a fresh clone `./ops` gets the binary like this:

1. **Already in `bin/` and up to date**: it uses it. Next to the binary, `bin/ops-linux-<arch>.src` holds a hash of the `tui/` code it was made from (`tui/source-hash.sh`). If the checkout's `tui/` hash differs, for example after a `git pull`, the binary is out of date and `./ops` gets a new one as below. `tools/push-and-run.sh` copies your laptop's `bin/` along, and `tui/build.sh` writes the hash, so binaries you built there are used as they are.
2. **Go installed**: it builds the binary from `tui/`.
3. **Otherwise**: it downloads the binary from the [latest GitHub release](https://github.com/owlendev/ops-scripts/releases) and checks it against the release's `checksums.txt`. If the checksum doesn't match, the binary isn't installed. Each release also publishes `tui-source.sha256`. If the latest release is the binary you already have (a release takes a few minutes after a push), `./ops` says so and starts the current UI.
4. **None of that works** (no internet, an unusual CPU): it starts the binary it already has, with a warning. If there's none, it opens `setup.sh` instead. That's a simpler whiptail menu with the same modules and settings, and it needs nothing extra.

So `git pull && sudo ./ops` updates the UI too. To force a fresh one anyway, delete `bin/` and run `./ops` again.

Using your own fork? Point the download at it: `sudo OPS_RELEASE_REPO=you/ops-scripts ./ops`.
