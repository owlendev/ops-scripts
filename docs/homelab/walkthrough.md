# Home lab walkthrough: from a fresh Proxmox to AdGuard, Kontor and your apps

What we actually did on 2026-11-28, in order, so the next time is smooth. Every problem
we hit is written next to the step where it happens. The ones that were bugs in
ops-scripts are fixed in the code; the ones that are about your network or devices
have their fix here.

[README.md](README.md) in this folder is the short reference, and [apps.md](apps.md) has every ops-app command with examples. This is the long version,
with the why.

```
STC router 192.168.1.1  (DHCP .150-.254, DNS → AdGuard)
│
├── Linksys access points (bridge mode: same network, no DHCP of their own)
│
└── Proxmox host 192.168.1.100  (Intel N100, 16 GB, SSD 512 GB + HDD 500 GB)
    ├── LXC 100 "dns"   192.168.1.2    AdGuard Home: ad blocking + *.home.internal → .50
    └── VM  101 "apps"  192.168.1.50   Docker + Caddy (https) + ops-app + Tailscale
            ├── /        100 GB on the SSD   apps, databases, nightly app backups
            └── /srv/data 300 GB on the HDD  media, photos, Nextcloud files
```

## Contents
1. [Network: the router and access points](#1-network-the-router-and-access-points)
2. [Proxmox: first login](#2-proxmox-first-login)
3. [The AdGuard machine (dns)](#3-the-adguard-machine-dns)
4. [Point the house at AdGuard](#4-point-the-house-at-adguard)
5. [The apps machine (apps)](#5-the-apps-machine-apps)
6. [Trust the certificate on each device](#6-trust-the-certificate-on-each-device)
7. [Kontor from GitHub](#7-kontor-from-github)
8. [Tailscale: your apps from anywhere](#8-tailscale-your-apps-from-anywhere)
9. [The HDD: backups and a data disk](#9-the-hdd-backups-and-a-data-disk)
10. [Apps: one line each](#10-apps-one-line-each)
11. [Everyday commands](#11-everyday-commands)
12. [When something breaks](#12-when-something-breaks)

---

## 1. Network: the router and access points

**Fixed addresses need room outside the router's DHCP pool.** Servers set their own
address; the router just must never hand that address to a phone.

STC router → LAN → DHCP:

| Field | Value | Why |
|---|---|---|
| DHCP Start | `192.168.1.150` | `.2`–`.149` become yours for servers |
| DHCP End | `192.168.1.254` | ~100 addresses for phones and laptops |
| Primary DNS | empty for now (later `192.168.1.2`) | see step 4 |
| Secondary DNS | **empty**, or a second AdGuard machine | a second server like 8.8.8.8 gets used at random: ads come back and `home.internal` names fail. A second AdGuard that copies the first is fine ([second DNS server](README.md#2-create-the-machines)) |

Our plan for fixed addresses: `.2` AdGuard, `.3`/`.4` the Linksys APs (optional),
`.50` apps VM, `.100` Proxmox.

**Port modes on the STC router:**
- *Route mode* = a normal LAN port on your network. Servers and access points go here.
- *Bridge mode* = connected straight to STC's line, outside your network. Only for an
  STC TV box (ours: port 4, the TV).

> **Hiccup: Proxmox unreachable (`ERR_ADDRESS_UNREACHABLE`).** Its cable was in port 4
> (bridge mode), so it wasn't on the home network at all. Move it to a route-mode port.

**Access points must be in bridge / AP mode**, not router mode. In router mode a Linksys
makes its own network (`10.x` addresses) behind the STC router: its devices get its DNS
instead of AdGuard, and you can't reach them from the main network.

> **Hiccup: the laptop had a `10.140.27.x` address.** It was behind the Linksys in router
> mode. Linksys → Connectivity → Internet Settings → Connection Type: **Bridge Mode**.
> The Wi-Fi name and password stay; the laptop then gets `192.168.1.x`. Its admin page
> moves to a new address (STC device list, or set Static IP `192.168.1.3` in the same screen).

## 2. Proxmox: first login

`https://192.168.1.100:8006` (https, port 8006). User `root`, realm *Linux PAM*.
"No valid subscription" appears at every login: click OK, it's normal and free.

**Once: switch to the free update source.** `proxmox` (left) → Updates → Repositories:
disable the two `enterprise` lines, Add → *No-Subscription*. Otherwise `apt` fails.

**Get ops-scripts** (left: `proxmox` → `>_ Shell`):
```bash
apt update && apt install -y git
git clone https://github.com/owlendev/ops-scripts.git && cd ops-scripts
./ops
```

> **Proxmox has no `sudo`.** In its Shell you are already root. Commands on the Proxmox
> host never start with `sudo`; commands inside your machines (`omar@apps`) do.
> The prompt tells you where you are: `root@proxmox:~#` vs `omar@apps:~$`.

## 3. The AdGuard machine (dns)

`./ops` → **New machine** → `dns`:

| Question | Answer |
|---|---|
| Name / ID | `dns` / `100` (the ID has nothing to do with the IP) |
| IP address | `192.168.1.2` (the `/24` is added for you) |
| DNS server | `192.168.1.1` (the router, for now) |
| Bridge / storage | `vmbr0` / `local-lvm` |
| CPU / RAM / disk | 1 / 512 MB / 4–8 GB |
| Login user | `omar` |
| SSH key | your laptop's **public** key (see below) |
| Local names / Web UI password | empty / empty (generated) |
| Timezone | `Asia/Riyadh` |

**An SSH key for the home lab**, on the laptop (not your GitHub key):
```bash
ssh-keygen -t ed25519 -C homelab -f ~/.ssh/adguard_auth
cat ~/.ssh/adguard_auth.pub        # paste this one line into "Paste a key"
```
`~/.ssh/config` so `ssh dns` / `ssh apps` just work:
```
Host dns 192.168.1.2
    HostName 192.168.1.2
    User omar
    IdentityFile ~/.ssh/adguard_auth
    IdentitiesOnly yes
# same block again for: Host apps 192.168.1.50
```

> **Hiccup: the key landed in `~` instead of `~/.ssh`.** `ssh-keygen` saves a bare name
> in the current folder. Give the full path (`-f ~/.ssh/name`) as above.

> **Hiccup (fixed in ops-scripts): the container wouldn't start ("Failed to spawn").**
> Proxmox's template list now has `arm64` next to `amd64`, and ops picked `arm64` for an
> Intel N100. It now picks the template for the host's CPU.

> **Hiccup (fixed): "a machine called dns exists already" after deleting it.** ops kept
> the deleted machine's settings. Deleted machines no longer block their name.

> **Hiccup (fixed): ssh-hardening failed in the container ("Job failed").** Debian 13
> runs `ssh.socket` and `ssh.service` together; restarting the socket was refused.

AdGuard's web UI: `http://192.168.1.2`, user `admin`, password:
```bash
pct exec 100 -- cat /root/adguard-admin.txt        # in the Proxmox Shell
```

**Blocklists** (Filters → DNS blocklists → Add → Choose from list): keep *AdGuard DNS
filter*, add *HaGeZi's Pro* and *OISD Big*. Skip Pro++/Ultimate and the phone-brand
tracker lists (they break app stores, sign-ins, and Samsung TVs).
If an app breaks (bank, Absher, delivery): Query Log → filter by the device's IP →
the red line at that moment → **Unblock**.

## 4. Point the house at AdGuard

Router → LAN → DHCP → **Primary DNS `192.168.1.2`**, Secondary **empty** → Save.
Devices switch when they reconnect (Wi-Fi off/on).

**And IPv6.** The router *also* announces a DNS server over IPv6, separately. If that's
the router itself, devices ask it for `home.internal` names, STC says "doesn't exist",
and the browser shows `DNS_PROBE_...`, seemingly at random.
- Best, if the router allows it: on the router's IPv6 page, announce **no** DNS over IPv6.
- Otherwise: set the router's IPv6 DNS server to **`fd53::53`**, AdGuard's **fixed** IPv6
  address (a second AdGuard, `dns2`, is `fd53::54`: put it as the secondary).

Why a fixed address: AdGuard's normal IPv6 address starts with STC's prefix, which changes
(router restart, power cut), and then the router points at nothing. At first we put that
address in the router anyway, and names broke every time STC changed the prefix. Now the dns
machine also has `fd53::53` (`ADGUARD_IPV6=auto` in the `dns` recipe), a private address that
never changes. It announces the `fd53::/64` range on the network itself (radvd; it never offers
itself as a router), so every device can reach it, whatever the router does. Devices get an
extra `fd53::…` address from this: that's normal.

**A dns machine made before this existed** doesn't have it yet. Inside it, add
`ADGUARD_IPV6=auto` to `/opt/ops-scripts/clients/dns.env` (or `sudo /opt/ops-scripts/ops` →
Setup → AdGuard → Fixed IPv6 address), then on the Proxmox host: **Machines → dns → Update**.
Update also lets Proxmox's firewall pass the announcements (`radv`), which it drops otherwise.

Check on a laptop: `resolvectl dns` should list only AdGuard (`192.168.1.2`, and `fd53::53`).
Or let the dns machine check it: **Audit & fix** there (`sudo /opt/ops-scripts/checks/audit.sh`)
checks the fixed address is up and announced, listens for the router's IPv6 announcement, and
asks the DNS server it names for a local name. It fails when that server doesn't know it, and
says what to put in the router.

## 5. The apps machine (apps)

`./ops` → **New machine** → `apps`:

| Question | Answer |
|---|---|
| IP / DNS | `192.168.1.50` / `192.168.1.2` |
| CPU / RAM / disk | 4 / 8192 (later 12288) / 100 GB |
| Apps domain | `home.internal` |
| User / key / timezone | as for `dns` |

It installs Docker, Caddy (https for every app), `ops-app`, and adds
`*.home.internal → 192.168.1.50` to AdGuard by itself.

Names for things outside Docker, then delete any hand-made AdGuard rewrites for them:
```bash
ops-app route proxmox https://192.168.1.100:8006 --insecure
ops-app route adguard 192.168.1.2:80
```

**Newer ops-scripts for an existing machine** (after `git pull` on Proxmox):
```bash
cd /root/ops-scripts && git pull
proxmox/new-machine.sh --refresh 101
```
It keeps the machine's own settings file (`/opt/ops-scripts/clients/apps.env`).

> **Hiccups (fixed): `--refresh` used to wipe `clients/apps.env`** (losing the Tailscale
> lines) **and got "Connection refused"** (the VM's firewall allows 6 new SSH connections
> per 30 s; it now uses one shared connection).

## 6. Trust the certificate on each device

Caddy is its own certificate authority. Install its root certificate **once per device**,
or browsers say "Not secure" (still encrypted, but unverified, so don't get used to it).
Download it from `http://ca.home.internal` and compare the fingerprint with `ops-app ca`.

| Device | How |
|---|---|
| Arch Linux (system, curl) | `sudo trust anchor --store home-apps-root.crt` |
| **Chrome / Brave on Linux** | they ignore the system list for added roots: `mkdir -p ~/.pki/nssdb; certutil -d sql:$HOME/.pki/nssdb -N --empty-password` (first time), then `certutil -d sql:$HOME/.pki/nssdb -A -t "C,," -n "Home apps" -i home-apps-root.crt`, quit the browser fully |
| Firefox | Settings → Privacy & Security → Certificates → Import |
| iPhone | Safari → download → Settings → Profile Downloaded → Install, **then** General → About → Certificate Trust Settings → on |
| Android | Settings → Security → Encryption & credentials → Install a certificate → CA certificate |
| Windows / macOS | see the page |

## 7. Kontor from GitHub

On the apps VM:
```bash
sudo ops-app deploy kontor git@github.com:owlendev/Kontor.git
```
The first run prints a **deploy key**: GitHub → Kontor → Settings → Deploy keys → Add
(write access **off**) → run the same command again. It uses `docker-compose.prod.yml`
(from Kontor's `.env.example`), sets `KONTOR_HOSTNAME=kontor.home.internal`, and turns off
Kontor's own Tailscale/Caddy, because the shared Caddy does that job.

**Two keys, don't mix them up:**

| Key | Lives on | For |
|---|---|---|
| `~/.ssh/adguard_auth` | your laptop | you logging in to `dns` / `apps` |
| `/srv/apps/.keys/kontor` | the apps VM | the VM reading the Kontor repo |

> **Hiccup: "Permission denied (publickey)" on update.** The VM's deploy key had been
> replaced on GitHub by the laptop key. Put the VM's back: `sudo cat /srv/apps/.keys/kontor.pub`.

Update later: `git push` on the laptop, then `ssh -t apps sudo ops-app update kontor`.
It backs up, pulls, rebuilds, checks it answers; `sudo ops-app rollback kontor` undoes it.
Your `.env` is never overwritten; `update` lists settings the new version added.

> **Hiccup (fixed): update stopped silently after listing the commits** when there were
> more than 15 (`git log | head` under `pipefail`).

## 8. Tailscale: your apps from anywhere

Only the apps VM runs Tailscale, as a **subnet router** for exactly two addresses.

1. `ssh apps`, then `sudo nano /opt/ops-scripts/clients/apps.env`, add:
   ```bash
   ENABLE_TAILSCALE=yes
   TAILSCALE_HOSTNAME=apps
   TAILSCALE_ADVERTISE_ROUTES="192.168.1.50/32 192.168.1.2/32"
   ```
2. `sudo /opt/ops-scripts/bootstrap.sh -c /opt/ops-scripts/clients/apps.env --only firewall,tailscale`
3. `sudo tailscale up --hostname=apps --advertise-routes=192.168.1.50/32,192.168.1.2/32`, open the link, sign in.
4. login.tailscale.com → Machines → `apps` → ⋯ → **Edit route settings** (approve both)
   and **Disable key expiry**. DNS → Add nameserver → Custom `192.168.1.2` →
   **Restrict to domain** `home.internal`.
   (Now also automatic: `TAILSCALE_SPLIT_DNS="home.internal=192.168.1.2"` in
   `apps.env`, and `TAILSCALE_API_KEY=tskey-api-…` in front of step 2's command.)

**Devices:** install Tailscale and sign in (Linux: `sudo tailscale up --accept-routes`),
plus the certificate. Family: **invite them as users**; "Share machine" doesn't include
subnet routes.
**New web service anywhere at home?** `ops-app route <name> <ip:port>`: it rides on `.50`,
no Tailscale change. Only for non-web access (SSH to another box) add its `/32` to the routes.

## 9. The HDD: backups and a data disk

Look first (both read-only):
```bash
smartctl -H -A /dev/sda      # health: Reallocated/Pending/Uncorrectable should stay ~0
mkdir -p /mnt/old && mount -o ro /dev/sda1 /mnt/old && ls -la /mnt/old; umount /mnt/old
```
Ours: a 2010 laptop drive, 2545 hours, **6 reallocated sectors**. Fine as a second copy;
not the only home for anything precious. Re-check every few months; replace if it climbs.

1. **Add it to Proxmox:** `proxmox` → Disks → select **`/dev/sda`** (check model/serial:
   *not* the SSD) → Wipe Disk; then Disks → Directory → Create: `/dev/sda`, ext4,
   name `hdd`. A *Directory* storage can hold backups **and** VM disks.
2. **Nightly backups:** Datacenter → Backup → Add: storage `hdd`, `02:00`, mode
   Snapshot, ZSTD, all machines; Retention: daily 7, weekly 4. (Apps back up at 03:30.)
3. **A data disk for the apps VM:** `101` → Hardware → Add → Hard Disk: SCSI, storage
   `hdd`, 300 GiB, qcow2, Discard on, Advanced → **Backup off** (a backup of it would sit on
   the same drive). Inside the VM:
   ```bash
   lsblk                                   # the new empty 300G disk, e.g. sdb
   sudo mkfs.ext4 -L data /dev/sdb
   sudo mkdir -p /srv/data
   echo 'LABEL=data /srv/data ext4 defaults,nofail 0 2' | sudo tee -a /etc/fstab
   sudo systemctl daemon-reload && sudo mount -a && df -h /srv/data
   ```
4. **More RAM:** `101` → Hardware → Memory → 12288 → **Reboot from Proxmox** (a reboot
   inside the VM doesn't apply hardware changes). Afterwards `df -h /srv/data` proves the
   disk mounts at boot.

**Not yet backed up:** `/srv/data` (media, photos, Nextcloud files). Give it its own copy
(USB drive or cloud) before you delete originals from phones: the `restic` module does that,
see [Copies elsewhere](README.md#copies-elsewhere-restic).

## 10. Apps: one line each

On the apps VM. `new` prepares the app (files, folders on `/srv/data`, its name);
`up` starts it. Each one appears on the dashboard by itself.

```bash
sudo ops-app new dash --template homepage && sudo ops-app up dash
sudo ops-app new nextcloud --template nextcloud && sudo ops-app up nextcloud
sudo ops-app new jellyfin --template jellyfin && sudo ops-app up jellyfin
sudo ops-app new immich --template immich && sudo ops-app up immich
sudo ops-app new pdf --template stirling-pdf && sudo ops-app up pdf
sudo ops-app new kavita --template kavita && sudo ops-app up kavita
sudo ops-app new audiobooks --template audiobookshelf && sudo ops-app up audiobooks
```

| App | Files on the HDD | First login |
|---|---|---|
| Homepage `dash` | none | none; own tiles: `/srv/apps/dash/config/my-services.yaml` |
| Nextcloud | `/srv/data/nextcloud` | `admin`, `sudo grep ADMIN_PASSWORD /srv/apps/nextcloud/.env`; then make a personal account, quotas per person |
| Jellyfin | `/srv/data/media/{movies,shows,music}` | setup wizard |
| Immich | `/srv/data/photos` | create the admin |
| Stirling-PDF `pdf` | none | none |
| Kavita | `/srv/data/books` | create an account |
| Audiobookshelf | `/srv/data/audiobooks`, `/podcasts` | create root user |

> **Hiccup: Nextcloud 502.** Only `new` had run; `ops-app ps nextcloud` was empty.
> Run `sudo ops-app up nextcloud`, then allow 1–3 minutes for its first install.

Delete an app: `sudo ops-app remove kavita --yes` (backs up first; keeps its files on
`/srv/data` and says where).

Chat and kanban: Nextcloud → Apps → **Talk** and **Deck**, same accounts.

## 11. Everyday commands

| Where | Command | What |
|---|---|---|
| apps | `ops-app list` | every name, where it goes, running or not |
| apps | `ops-app doctor` | checks Caddy, DNS, every app |
| apps | `sudo ops-app logs <app>` / `ps <app>` | why an app misbehaves |
| apps | `sudo ops-app update kontor` / `rollback kontor` | new Kontor code / undo |
| apps | `sudo ops-app backups` | list app backups |
| Proxmox | `proxmox/new-machine.sh --list` | machines made by ops |
| Proxmox | `proxmox/new-machine.sh --refresh 101` | new ops-scripts into a machine |
| Proxmox | `proxmox/new-machine.sh --remove 101 --destroy` | delete a machine (+ its AdGuard name) |
| laptop | `ssh apps` / `ssh dns` | log in |

## 12. When something breaks

| Symptom | Cause | Fix |
|---|---|---|
| All `*.home.internal` fail with `DNS_PROBE_...`, internet fine | Devices asking a DNS server that isn't AdGuard, usually the router's **IPv6** one, or one pointing at AdGuard's old STC-prefixed IPv6 address | `resolvectl dns` on the laptop. Set the router's IPv6 DNS to `fd53::53` (the fixed address, [4](#4-point-the-house-at-adguard)), or turn IPv6 DNS off there. The audit on the dns machine says which |
| No internet names at all, anywhere | AdGuard (or Proxmox) is down | Start it; emergency: clear Primary DNS in the router |
| `https://x.home.internal` → 404 "No app is set up" | Caddy works, no route with that name | `ops-app list`; `new`/`deploy`/`route` it |
| → 502 | Route exists, the app isn't answering | `sudo ops-app ps <app>`; `up` it; wait for first start; `logs` |
| "Not secure" | Certificate not installed in *that* browser/device | Section 6 (Chrome/Brave on Linux need the NSS step) |
| TV says DNS problem | Its port is in bridge mode, or AdGuard blocks a domain it needs | TV network screen; AdGuard Query Log → Unblock |
| `sudo: command not found` | You're on the Proxmox host | Drop `sudo` there |
| ops-app update: Permission denied (publickey) | VM's deploy key missing on GitHub | Section 7 |
| A step of New machine fails | It prints why + How to fix | Fix, then `proxmox/new-machine.sh --resume <id>` |
