# Home lab on Proxmox

Run Kontor, Nextcloud and anything else on Proxmox, each at its own name with HTTPS, for your network only. Later you can reach them from anywhere through Tailscale. `./ops` on the Proxmox host creates the machines for you from *recipes*, and explains each step as it goes.

**First time?** [walkthrough.md](walkthrough.md) is the full story of a real setup (router, AdGuard, Kontor, Tailscale, the second disk, the apps), with every problem we hit and its fix, and a "when something breaks" table.

```
Proxmox
├── LXC "dns"   192.168.1.2    AdGuard Home: ad blocking + *.home.internal -> 192.168.1.50
│                (and fd53::53, its fixed IPv6 address for the router)
└── VM  "apps"  192.168.1.50   Docker
      ├── caddy       the ONLY container with ports (80, 443); picks the app by name
      ├── kontor      ┐ on the shared "proxy" network, no ports of their own,
      ├── nextcloud   │ so apps can never clash over a port
      │    └── db, redis   (private to Nextcloud: Caddy and other apps can't see them)
      └── ...         ┘
```

**How a request flows** (the long version, with Caddy's real config: [how-it-works.md](how-it-works.md)): your laptop asks AdGuard for `nextcloud.home.internal` and gets `192.168.1.50`. The browser connects to port 443 there, and Caddy reads the name and forwards the request to the `nextcloud` container. Every app uses the same port 443; only the name differs.

**Certificates:** Caddy runs its own small certificate authority and gives every app a certificate automatically. You install Caddy's root certificate **once per device**, and every app (now and later) shows a padlock. If you'd rather install nothing, buy a domain on Cloudflare and set `PROXY_TLS=cloudflare`: Caddy then gets real Let's Encrypt certificates through Cloudflare's DNS. Nothing is exposed to the internet either way.

**Security, by default:** Caddy answers only the LAN and the tailnet (`PROXY_ALLOW_FROM`); anyone else gets 403, even if a port is forwarded by mistake. Apps publish no ports. Databases sit on each app's private network. Caddy runs read-only with no Linux capabilities except binding ports 80/443. Proxmox's web UI and SSH are never port-forwarded.

## 1. Run ops on the Proxmox host

Everything is created from the Proxmox host itself. In the Proxmox web UI → your node → **Shell** (or `ssh root@<proxmox>`):

```bash
apt install -y git
git clone https://github.com/owlendev/ops-scripts.git && cd ops-scripts
./ops
```

On a Proxmox host, the menu starts with **New machine** and **Machines**. (**Guided setup** there changes the Proxmox host itself, which you usually don't want.)

## 2. Create the machines

**New machine** lists *recipes*: what kind of machine each is and what runs on it. Move through them to read what each one does, then press Enter on one. It asks a few questions (name, a free fixed IP, your login user and SSH key, the recipe's own settings) and shows every step before anything is created. Then it:

1. checks the plan: the ID, name and IP are free, and the storage and bridge exist;
2. downloads Debian once (a container template, or Debian's cloud image for VMs, checksum verified);
3. creates the LXC (unprivileged) or VM (cloud-init);
4. starts it and waits until it's online;
5. creates your login user with your SSH key and sudo;
6. copies ops-scripts into it (`/opt/ops-scripts`) with its settings (`clients/<name>.env`);
   for a container, also turns on its Proxmox firewall with the ports those settings open (SSH, HTTP/HTTPS, DNS on the AdGuard machine, `FIREWALL_EXTRA_PORTS`), since UFW may not run in an unprivileged container. These rules apply once the firewall is on for the whole datacenter (**Datacenter → Firewall → Options → Firewall: Yes**; it warns until then);
7. runs the recipe's modules inside it, each one explaining itself;
8. links things up: when the apps VM and the AdGuard machine both exist, `*.home.internal` points at the apps VM.

Make them in this order:

1. **`dns`** (LXC): AdGuard Home. Give it a fixed IP like `192.168.1.2`. Afterwards, set your **router's** DHCP DNS server to that IP.
2. **`apps`** (VM): Docker + Caddy + `ops-app`. Give it a fixed IP like `192.168.1.50`. Its DNS server defaults to the AdGuard machine.
3. On each device: open `http://ca.home.internal` and install the certificate (or run `ops-app ca` on the VM for the steps).
4. On the VM: `ops-app doctor` checks Caddy, DNS, and every app.

**When a step fails**, it prints **why** and **How to fix**, and the machine is kept. Fix the cause, then open **New machine → finish <name>** (or run `proxmox/new-machine.sh --resume <id>`). That re-runs the remaining steps, and anything already done is quick. **Machines** lists what exists, how to log in, and anything unfinished.

**Newer ops-scripts for a machine you already made:** on the Proxmox host, `cd /root/ops-scripts && git pull`, then **Machines** → the machine → **Update** (or `proxmox/new-machine.sh --refresh <id>`). It copies the new version in and re-runs the machine's setup. The settings file inside the machine (`/opt/ops-scripts/clients/<name>.env`) is kept, so changes you made there (like turning on Tailscale) stay.

**Removing a machine:** **Machines** → the machine → **Delete** (you type its name to confirm). It shuts it down, deletes it and its disks from Proxmox, and takes its `*.home.internal` name out of AdGuard. Deleted it in Proxmox already? **Machines** shows it as deleted: **Forget** it. From the shell: `proxmox/new-machine.sh --remove <id>` (add `--destroy` to delete a machine that still exists).

**A second DNS server.** With one AdGuard machine, every device loses DNS while it's down. Make a second one from the same `dns` recipe (name it e.g. `dns2`, IP `192.168.1.3`): ops sees the first one and makes the new one a copy. It copies the first one's settings (blocklists, rewrites, upstreams, clients) every 10 minutes, so set things up only in the first one's web UI. Then in the router, set the **secondary** DHCP DNS server to the second one's IP. Because both answer the same, it doesn't matter which one a device asks.

**Without the UI**, the same works from the shell:

```bash
proxmox/new-machine.sh --recipe dns --name dns --ip 192.168.1.2/24 \
     --user omar --ssh-key "$(cat ~/.ssh/id_ed25519.pub)"
proxmox/new-machine.sh --list
```

## Recipes: more machines later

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

## 3. Add apps

Everything about apps (your own from Git like Kontor, ready-made templates like Jellyfin
or Immich, names for things outside Docker, updates, backups, removing) is in
**[apps.md](apps.md)**, with examples.

## 4. Later: Tailscale (from anywhere)

You don't need Kontor's own Tailscale container for this. Run Tailscale **once, on the apps VM**, and let it share the two LAN addresses:

1. On the apps VM, in `/opt/ops-scripts/clients/apps.env`: `ENABLE_TAILSCALE=yes`, and `TAILSCALE_ADVERTISE_ROUTES` with the apps VM and DNS box addresses (e.g. `"192.168.1.50/32 192.168.1.2/32"`). Then `sudo /opt/ops-scripts/bootstrap.sh -c /opt/ops-scripts/clients/apps.env --only firewall,tailscale`.
2. Tailscale admin console → **Machines** → the VM → **Edit route settings** → approve both routes, and **Disable key expiry**.
3. **DNS** → **Add nameserver** → Custom → `192.168.1.2` → **Restrict to domain** `home.internal`.

   Steps 2 and 3 can be done for you: add `TAILSCALE_SPLIT_DNS="home.internal=192.168.1.2"` to the same file, and add `TAILSCALE_OAUTH_CLIENT_ID=…` from an OAuth client, and run step 1's command with its secret in front: `sudo TAILSCALE_OAUTH_CLIENT_SECRET=tskey-client-… /opt/ops-scripts/bootstrap.sh …` (an API key, `TAILSCALE_API_KEY=tskey-api-…`, works too but expires). See [Tailscale](../tailscale.md#2-add-a-server).
4. On your phone, install Tailscale and the root certificate. `https://kontor.home.internal` now works away from home too, with the same name and certificate as on the LAN.

Caddy already allows Tailscale addresses (`100.64.0.0/10`), so there's nothing to change there.

## Backups

Proxmox → **Datacenter → Backup**: back up both machines nightly. Everything lives in the VM: app folders in `/srv/apps`, data in Docker volumes, and Caddy's CA in the `proxy_caddy-data` volume. Keep backups private: the CA's private key is in them.

No nightly job yet? On the Proxmox host: `proxmox/new-machine.sh --backup-job`. It backs up every machine at 02:00 to a storage that isn't the system disk (`--storage hdd` to pick one), keeping 7 daily and 4 weekly, and does nothing if a job for all machines exists already. Each new machine also warns if no job includes it.

Big files on a second disk (`/srv/data`: media, photos, Nextcloud files) are in neither backup. Setting up the second disk and the backup job, step by step: [walkthrough.md, step 9](walkthrough.md#9-the-hdd-backups-and-a-data-disk).

**Know when a backup fails:** turn on the `alerts` module on the apps VM, and a failed app backup or
copy elsewhere sends a message to your phone. See [Alerts](../alerts.md).

### Copies elsewhere (restic)

Everything above sits in the same house, mostly on the same drive. The `restic` module makes
a nightly **encrypted** copy of `/srv/data` and the app backups (`/srv/backups`) somewhere else:
a USB drive, or a cloud bucket (Backblaze B2, S3, any `rclone` remote). Only changed data is sent
after the first copy. On the apps VM, in `/opt/ops-scripts/clients/apps.env`:

```bash
ENABLE_RESTIC=yes
RESTIC_REPOSITORY=b2:my-bucket:home          # or /mnt/usb/restic for a mounted USB drive
# RESTIC_EXCLUDE="/srv/data/media/movies"    # e.g. leave out what you can download again
```

Then, with the cloud login given once (it's kept, root-only):

```bash
sudo RESTIC_ENV="B2_ACCOUNT_ID=… B2_ACCOUNT_KEY=…" /opt/ops-scripts/bootstrap.sh -c /opt/ops-scripts/clients/apps.env --only restic
sudo cat /etc/ops-restic/password     # save it in your password manager NOW: without it, the copies can't be read
sudo ops-restic backup                # the first copy (can take hours); afterwards nightly at 04:30
```

- A USB drive must be mounted (e.g. `/mnt/usb` in `/etc/fstab` with `nofail`). If it isn't,
  the copy refuses to run instead of filling the system disk, and the audit shows it.
- **Audit & fix** fails when the last copy failed or is more than 36 hours old; Enter copies now.
- Once a week the copy also reads back 5% of the data to prove it's readable.
- **Try a restore**, so you know it works: `sudo ops-restic test-restore` brings the app backups
  back from the newest copy into a temporary folder, has restic verify every file, prints how many
  files and how long it took, and deletes them again (another folder: `sudo ops-restic test-restore
  /srv/data/photos`; short on room: `--into /mnt/usb/tmp`). The audit warns until you've done one,
  and again after 6 months.
- To look at the files yourself: `sudo ops-restic restore latest /tmp/restore /srv/data/photos`,
  then look in `/tmp/restore/srv/data/photos`.

**When the apps VM is gone**, on a new one: make the apps VM again (**New machine** → `apps`), set
up the `restic` module with the same `RESTIC_REPOSITORY` and `RESTIC_PASSWORD` (the one you saved),
and bring the folders back. Restoring straight over `/` is refused on purpose, so restore into a
folder and move things into place: `sudo ops-restic restore latest /srv/restore`, then
`sudo mv /srv/restore/srv/data/* /srv/data/` (the same for `/srv/backups`). Do it before the new VM's
first nightly copy (04:30): `latest` is the newest copy from any machine, and after that it would be
the new, empty one. `sudo ops-restic snapshots` lists them all, to pick by ID instead.

Then each app: make it again **with the same name**, and restore its newest backup from
`/srv/backups/<name>/`. Run the restore first and it tells you the exact `ops-app new` or
`ops-app deploy` command (backups made from now on record where each app came from):
`sudo ops-app restore <name> <file> --yes`, make the app as it says, then the same restore again.
