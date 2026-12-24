# Apps on the apps VM (ops-app)

Every app on the apps VM gets its own name with HTTPS, `https://<name>.home.internal`,
and you never pick ports or edit Caddy's config. `ops-app` does it. Run it on the apps VM
(`ssh apps`). Typing `sudo ops-app` with nothing after it opens the **Apps** screen of the
ops UI, which does all of it from menus. `ops-app help` lists the commands.

- [How it works](#how-it-works)
- [Ready-made apps (templates)](#ready-made-apps-templates)
- [Your own app from Git (Kontor, a website, a SaaS)](#your-own-app-from-git-kontor-a-website-a-saas)
- [Any Docker image](#any-docker-image)
- [Names for things outside Docker](#names-for-things-outside-docker)
- [Backups](#backups)
- [Examples](#examples)
- [All commands](#all-commands)

## How it works

```
https://jellyfin.home.internal
        │  AdGuard: *.home.internal → 192.168.1.50
        ▼
   Caddy (ports 80/443, the only container with ports)
        │  reads the name, forwards on the shared "proxy" network
        ▼
   jellyfin container, port 8096 (no ports of its own)
```

- **Where things live:** each app in `/srv/apps/<name>/` (its `compose.yml`, `.env`,
  small config folders) on the fast system disk. Big files (media, photos, Nextcloud
  files) in `/srv/data/...`, the second disk, when the template uses it.
- **`new` prepares, `up` starts.** `ops-app new` writes the files and the name; nothing
  runs until `ops-app up`. A name without a running app answers **502**.
- **The dashboard** (`--template homepage`) gets a tile for every app by itself.
- **Every route change is checked** with `caddy validate` first. If Caddy rejects it,
  the change is undone, so the running config is never broken.

How Caddy, the names and the proxy network work underneath, with the real config:
**[how-it-works.md](how-it-works.md)**.

## Ready-made apps (templates)

One line each: `sudo ops-app new <name> --template <template> && sudo ops-app up <name>`.
The name is yours to choose; it becomes `https://<name>.home.internal`.

| Template | What | Its big files | First login |
|---|---|---|---|
| `homepage` | Dashboard of all your apps; updates itself | none | none |
| `nextcloud` | Files, sharing, calendar, contacts (+ Talk, Deck) | `/srv/data/nextcloud` | `admin` / `NEXTCLOUD_ADMIN_PASSWORD` in its `.env` |
| `jellyfin` | Movies, shows, music (your own Netflix) | `/srv/data/media/{movies,shows,music}` | setup wizard |
| `immich` | Photos and videos from your phone (Google Photos) | `/srv/data/photos` | create the admin |
| `stirling-pdf` | PDF tools: merge, split, compress, OCR, sign | none | none |
| `kavita` | Books, comics, manga, PDFs to read | `/srv/data/books` | create an account |
| `audiobookshelf` | Audiobooks and podcasts | `/srv/data/audiobooks`, `/srv/data/podcasts` | create the root user |
| `neko-brave` | Brave with ad blocking, streamed to a TV or any browser ([below](#brave-for-the-tv-neko-brave)) | none | any name, the password you chose |
| `basic` | Starting point for any image (used by `--image`) | you add volumes | |

Databases and settings stay on the system disk and are in the nightly backup. Big
files on `/srv/data` are **not** (too big): give that disk its own copy.

### Brave for the TV (neko-brave)

A Brave browser that runs on the apps VM and shows up in a browser tab, with sound
(it uses [neko](https://github.com/m1k1o/neko)). Open it on a TV that has no ad blocker: the
browsing happens on the server, with Brave's Shields, uBlock Origin Lite and SponsorBlock,
behind AdGuard.

```bash
sudo ops-app new brave --template neko-brave && sudo ops-app up brave
```

`new` asks for the password to open it (in the ops UI: **Apps → Add an app → neko-brave**).
Empty means no password: anyone on your network or tailnet can open it and use it. Open
`https://brave.home.internal`, type any name and that password. It's `NEKO_PASSWORD` in
`/srv/apps/brave/.env`: change it there (or empty it), then `sudo ops-app up brave`. The
password gives full control, taking it back from another screen included. A login lasts
30 days, restarts included.

- **The video doesn't go through Caddy.** It uses UDP port 52000 on the VM's LAN address
  (`NEKO_LAN_IP` in `.env`, filled in for you), not published to the internet. If the
  VM's address changes, or the app is restored on another machine, `ops-app up` puts the
  new address in, and `ops-app doctor` warns when it's wrong. If the page opens but
  stays black, that port is the first thing to check.
- **It's a guest browser.** Sign-ins and history are forgotten when it restarts.
  Downloads, bookmarks and saved passwords are turned off by the image.
- **CPU:** it plays the video and compresses the stream for the TV on the CPU. Start at
  `NEKO_SCREEN=1280x720@30` (the default); `1920x1080@30` uses about twice as much. On
  Proxmox set the VM's CPU **Type** to `host` (VM → Hardware → Processors, then Shutdown
  and Start the VM): the default `kvm64` hides AVX2, which video relies on.
- **The certificate on a TV:** most TVs can't install the `ca.home.internal` certificate.
  LG (webOS) can't: "Proceed anyway" gives a white page, because the TV still blocks the
  page's live connection. Such a TV needs a certificate it already trusts: your own
  domain with `PROXY_TLS=cloudflare`.
- **Easier to use with** a wireless keyboard with a touchpad plugged into the TV.

## Your own app from Git (Kontor, a website, a SaaS)

Anything with a `Dockerfile` and a compose file:

```bash
sudo ops-app deploy kontor git@github.com:owlendev/Kontor.git
```

One command, safe to re-run. It:

1. **gets the code**. For a private repo (SSH URL), it makes a read-only **deploy key**
   for that one repo, prints it, and says where to add it (GitHub/GitLab/Gitea → repo →
   Settings → Deploy keys). Add it, then run the same command again.
2. **makes `.env` from `.env.example`** (root-only, never committed):
   - hostname and URL settings (`*_HOSTNAME`, `*_DOMAIN`, `*ALLOWED_HOSTS*`, `APP_URL`,
     `BASE_URL`...) get `https://<name>.home.internal`, replacing `localhost`;
   - empty internal secrets (`SECRET_KEY`, `*_PASSWORD`, `JWT_SECRET`...) get random values;
   - keys from other services (`SMTP_*`, `STRIPE_*`, `AWS_*`...) are left for you, and every
     setting still empty is listed with its comment from `.env.example`;
   - a name it can't guess? Say what it is with a comment line above it in `.env.example`
     ([details](#settings-it-cant-guess));
   - compose profiles that only add the app's own front door (Kontor's
     `tailscale`/`caddy`/`cloudflare`) are turned off, since the shared Caddy does that job.
3. **puts it behind Caddy**: picks the web service and joins it to the proxy network.
   It also warns about published ports.
4. **builds and starts it**, and finds the port (compose file, then Dockerfile `EXPOSE`).
5. **checks it answers** at `https://<name>.home.internal`. If not, it shows the last log
   lines and what to try.

Then, for its whole life:

```bash
sudo ops-app update kontor      # backs up, pulls, rebuilds, checks it answers; says how to undo if not
sudo ops-app rollback kontor    # back to the version before the last update
sudo ops-app env kontor         # its settings (secrets hidden), and what's still empty
```

### What can be updated?

```bash
sudo ops-app outdated            # every app (or: outdated kontor)
```

Looks, and changes nothing: for apps from Git, how many new commits there are; for apps from an
image, whether the tag they use has a newer image; for Nextcloud, whether the next major version is
out. Next to each it prints the command that updates it. In the UI: **Apps → What can be updated**.

### Disk space after updates

Every successful `update`, `deploy`, `pull` and `upgrade` ends with a clean-up: build cache
unused for 7 days, and images with no name (the version before). It says how much that
freed. Volumes and named images are never touched, and `rollback` still works: it rebuilds
the previous version from Git, and the recent cache keeps that fast. A failed update
cleans nothing. For the whole machine: `sudo checks/clean.sh` ([Docker's
storage](../modules.md#dockers-storage)).

### Update by itself when you push

You don't need this: `outdated` and `update` do it by hand. It's off by default, per app, because
an update can change data, and nothing runs in the background until you turn it on for an app:

```bash
sudo ops-app auto kontor on      # off: sudo ops-app auto kontor off
sudo ops-app auto                # which apps do, and any version that failed
```

Every 10 minutes (`APPS_AUTO_EVERY`) the VM looks for new commits on the app's branch. When there
are some, it runs the normal `update`: backup, build, check it answers. The app stops for a
moment during the backup, whatever the time of day.

- **A version that doesn't build or answer** is rolled back, and not tried again. Your next push is.
  `sudo ops-app auto` and the audit say so.
- **Only the code goes back.** If the broken version changed the database when it started, restore the
  backup made just before it: `sudo ops-app backups kontor`.
- **An app you rolled back or restored yourself stays there** until you run `ops-app update` on it.
- It checks that the app *answers* (any page below HTTP 500), not that it works. Push to that
  branch only what you'd deploy.
- What it did: `journalctl -u ops-app-auto --since today`.

There's no webhook on purpose: the VM asks the Git server, so nothing at home has to be reachable
from the internet.

### Settings it can't guess

`deploy` decides from a setting's name whether it's an address or a secret. For other names, put
a comment line above the setting in the repo's `.env.example`:

```bash
# Signs the download links
# ops-app: secret
LINK_SIGNER=
# ops-app: url
WHERE_AM_I=
```

`secret` = a random value, `url` = `https://<name>.home.internal`, `host` = the same without
`https://`, `skip` = leave it for me (for a name that looks like a secret but comes from
another service). Only empty settings are filled (addresses also when they say `localhost`).

### Updates and your settings

Your `.env` is never overwritten by an update. When the new code has settings your
`.env` lacks, `update` lists them.

**Two different keys:** the deploy key lives on the VM (`/srv/apps/.keys/<name>`) and
lets the VM read that one repo. Your laptop's SSH key is for you logging in. Don't
replace one with the other on GitHub.

`adopt` puts an existing compose project behind Caddy without Git: it adds a small
`compose.proxy.yml` and lists it in `COMPOSE_FILE` in the project's `.env`. Your own
compose files stay untouched.

## Any Docker image

```bash
sudo ops-app new uptime --image louislam/uptime-kuma:1 --port 3001
```
`--port` is the port **inside** the container (the image's docs say which). This uses the
`basic` template: add a volume for the app's data before starting it (see
[example 2](#2-add-an-app-that-has-no-template-uptime-kuma)).

## Names for things outside Docker

```bash
sudo ops-app route proxmox https://192.168.1.100:8006 --insecure   # https with a self-signed cert
sudo ops-app route adguard 192.168.1.2:80
sudo ops-app unroute proxmox                                       # remove the name
```
Anything at home with a web page can get a name this way: a NAS, a printer, the router.
Over Tailscale it works too, with no Tailscale change, because Caddy (on `.50`) does the
forwarding.

## Backups

Every night (`APPS_BACKUP_TIME`, default 03:30), each app is stopped for a few seconds
while its data volumes and its files that aren't in Git (`.env`, config folders) are
copied to `/srv/backups/<app>/`. Caddy's certificate authority is included. Only the
newest 4 per app are kept (`APPS_BACKUP_KEEP`); each new backup deletes the oldest. They
hold secrets, so they're root-only.

**Audit & fix** fails when the last nightly run failed, or an app has no backup from the last
36 hours. Backups, updates and
restores run one at a time: a second one waits for the first.

Volumes that are only a **cache** are left out, so backups stay small and the app's pause
stays short: any volume whose name ends in `cache`, `builder`, `buildkit` or `tmp` (Kontor's
`kontor-builder`, which holds every image its builder made). The app rebuilds them by
itself. To choose yourself, add a line to the app's `.env`:
```bash
OPS_BACKUP_SKIP=kontor-builder,build-cache   # leave out exactly these
OPS_BACKUP_SKIP=                             # leave out nothing
```
Kontor's own backups live inside `kontor-data`, so they're still copied. That's on purpose:
they're your safest copy. Proxmox backups of the VM are the
whole-machine layer on top. Kontor's own encrypted backups (Settings → Backups) stay
your main backup for Kontor.

```bash
sudo ops-app backup kontor                   # now
sudo ops-app backups                         # list
sudo ops-app restore kontor <file> --yes     # makes a backup of now first, so it can be undone
```

## Examples

### 1. Add a ready-made app (Jellyfin) and fill it

```bash
sudo ops-app new jellyfin --template jellyfin
sudo ops-app up jellyfin
```
Open `https://jellyfin.home.internal`, follow the wizard, add a library from
`/media/movies`. Then copy movies from your laptop. `/srv/data` belongs to root, so
make the media folder yours once (on the VM):
```bash
sudo chown -R omar:omar /srv/data/media
```
then from the laptop:
```bash
rsync -avP ~/Videos/Movies/ apps:/srv/data/media/movies/
```
Jellyfin → Dashboard → Libraries → **Scan All Libraries** (or wait for its daily scan).
Jellyfin mounts the folder read-only, so it can never delete your files.

### 2. Add an app that has no template (Uptime Kuma)

```bash
sudo ops-app new uptime --image louislam/uptime-kuma:1 --port 3001
sudo nano /srv/apps/uptime/compose.yml
```
Uncomment the volume lines and set the path the image keeps its data in (its docs say
`/app/data`):
```yaml
    volumes:
      - data:/app/data
...
volumes:
  data:
```
```bash
sudo ops-app up uptime          # https://uptime.home.internal
```
Without a volume the app works, but loses its data when it's recreated.

### 3. Deploy your own app from GitHub

Your repo needs a `Dockerfile`, a compose file, and ideally a `.env.example`:
```bash
sudo ops-app deploy shop git@github.com:you/shop.git
# → prints a deploy key: GitHub → shop → Settings → Deploy keys → Add (write access off)
sudo ops-app deploy shop git@github.com:you/shop.git      # same command again
sudo ops-app env shop                                     # what's still empty (e.g. SMTP)
sudo nano /srv/apps/shop/.env && sudo ops-app up shop     # fill in, apply
```
Later, after `git push` on your laptop:
```bash
ssh -t apps sudo ops-app update shop
```

### 4. Give the router or a NAS a name

```bash
sudo ops-app route router http://192.168.1.1
sudo ops-app route nas 192.168.1.60:5000
```
`https://router.home.internal`, `https://nas.home.internal`, both on the dashboard.

### 5. Your own tiles on the dashboard

`sudo nano /srv/apps/dash/config/my-services.yaml`:
```yaml
- Links:
    - GitHub:
        href: https://github.com/owlendev
        icon: github.png
    - STC router:
        href: http://192.168.1.1
        icon: mdi-router-wireless
```
Reload the page. ops-app writes `services.yaml` (the automatic "Apps" group) and adds
this file at the end; it never changes this one.

### 6. Update an app that runs an image

```bash
sudo ops-app outdated            # is there a newer image?
sudo ops-app backup jellyfin     # a way back
sudo ops-app pull jellyfin       # newest image of the tag in compose.yml, then restart
```
Images pinned to a version (`nextcloud:32-apache`) only move when you change the tag.
Nextcloud must go one major version at a time (32 → 33 → 34), and `ops-app upgrade` does that:

```bash
sudo ops-app upgrade nextcloud --yes          # to the newest major version, one at a time
sudo ops-app upgrade nextcloud --to 33 --yes  # or only up to 33
```
Before each step it backs the app up, then moves the tag up by one, starts it, waits for
Nextcloud to finish upgrading its database, and adds missing database indices. It says
which apps inside Nextcloud it turned off because they don't support the new version yet.
If a step fails, it prints the `ops-app restore` line that goes back to the version before.
Your files on `/srv/data` aren't in those backups, but an upgrade doesn't change them.

### 7. Something's wrong with an app

```bash
ops-app list                     # does it have a name, is it running?
sudo ops-app ps nextcloud        # each container and its state
sudo ops-app logs nextcloud      # live log (Ctrl+C to stop)
ops-app doctor                   # Caddy, DNS, every app
```
404 = no app with that name; 502 = the name exists but the app isn't answering
(not started, still starting, or crashing: see `logs`).

### 8. Undo a bad day

```bash
sudo ops-app rollback kontor                      # code back to before the last update
sudo ops-app backups kontor                       # or pick a backup...
sudo ops-app restore kontor /srv/backups/kontor/kontor-20261128-033000.tar.gz --yes
```

### 9. Remove an app

```bash
sudo ops-app remove kavita --yes
```
Backs it up, deletes its containers, volumes, name and folder, and keeps its files on
`/srv/data` (it says where; delete them yourself if you want them gone).

## All commands

| Command | What |
|---|---|
| `ops-app new <name> --template T` | Prepare an app from a template |
| `ops-app new <name> --image IMG --port N` | Prepare an app from any image |
| `ops-app deploy <name> <git-url> [--branch B]` | Your own app from Git: clone, `.env`, build, name, check |
| `ops-app adopt <name> --port N` | Put an existing compose project behind Caddy |
| `ops-app route <name> <address> [--insecure]` / `unroute <name>` | A name for something outside Docker / remove a name |
| `ops-app up \| down \| restart \| pull \| ps \| logs <name>` | docker compose in the app's folder |
| `ops-app update <name>` / `rollback <name>` | New code from Git (backup first) / undo |
| `ops-app outdated [<name>]` | [What can be updated](#what-can-be-updated), and with which command (changes nothing) |
| `ops-app auto [<name> on\|off]` | [Update by itself](#update-by-itself-when-you-push) when you push / which apps do |
| `ops-app env <name>` | Its settings, secrets hidden, and what's empty |
| `ops-app backup <name>\|--all`, `backups`, `restore <name> <file> --yes` | Backups |
| `ops-app remove <name> --yes` | Delete an app (backup first; files on `/srv/data` kept) |
| `ops-app list`, `doctor`, `ca`, `reload` | Overview, health check, certificate help, reload Caddy |
