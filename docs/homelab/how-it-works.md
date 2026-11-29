# How ops-app and Caddy work

What happens between typing `https://jellyfin.home.internal` and seeing Jellyfin, which
files make it happen, and what `ops-app route`, `new`, `deploy` and `unroute` change.
Every snippet here is the real config or code; you can look at each one on your apps VM.

- [The journey of one request](#the-journey-of-one-request)
- [The files on the apps VM](#the-files-on-the-apps-vm)
- [The main Caddyfile](#the-main-caddyfile)
- [One file per app: sites/*.caddy](#one-file-per-app-sitescaddy)
- [How Caddy reaches a container: the proxy network](#how-caddy-reaches-a-container-the-proxy-network)
- [What ops-app route does, step by step](#what-ops-app-route-does-step-by-step)
- [What ops-app unroute does](#what-ops-app-unroute-does)
- [Certificates: Caddy's own authority](#certificates-caddys-own-authority)
- [Who may connect](#who-may-connect)
- [Try it yourself](#try-it-yourself)

## The journey of one request

```
 your laptop                AdGuard (.2)              apps VM (.50)
 ───────────                ────────────              ─────────────────────────────────────
 1. "where is jellyfin.home.internal?"
    ──────────────────────► rewrite *.home.internal
    ◄────────────────────── = 192.168.1.50
 2. HTTPS to 192.168.1.50:443, saying "I want jellyfin.home.internal" (SNI / Host)
    ─────────────────────────────────────────────────► caddy container (ports 80/443)
                                                        3. finds the site block for
                                                           jellyfin.home.internal
                                                        4. reverse_proxy jellyfin:8096
                                                           ──► over the "proxy" network
                                                               to the jellyfin container
 5. ◄──────────────────────────────────────────────── the page, encrypted with a
                                                       certificate from Caddy's own CA
```

1. **DNS.** AdGuard has one rule: anything ending in `.home.internal` is `192.168.1.50`.
   So *every* app name, including ones that don't exist yet, leads to the apps VM.
   (Creating the apps VM added that rule; you'll see it in AdGuard → Filters → DNS rewrites.)
2. **One door.** Only Caddy listens on ports 80 and 443. The browser tells Caddy which
   name it wants (in the TLS handshake and the `Host` header).
3. **Name → site block.** Caddy has one block per name. No block? The catch-all answers
   **404** "No app is set up at …".
4. **Site block → container.** `reverse_proxy jellyfin:8096` means "forward to whatever
   answers to the name `jellyfin` on port 8096". Docker's network makes that name work.
   If nothing answers there: **502**.
5. **Encryption.** Caddy holds a certificate for `jellyfin.home.internal`, signed by its
   own certificate authority, which your device trusts once you install its root.

That's why apps never fight over ports: they all sit behind the same port 443, and only
the **name** differs.

## The files on the apps VM

```
/srv/apps/
├── _proxy/                       Caddy itself
│   ├── compose.yml               the Caddy container (the only one with ports)
│   ├── .env                      APPS_DOMAIN, PROXY_ALLOW_FROM... (root only)
│   ├── conf/
│   │   ├── Caddyfile             the main config, written by the app-proxy module
│   │   └── sites/                ONE FILE PER NAME, written by ops-app
│   │       ├── kontor.caddy
│   │       ├── jellyfin.caddy
│   │       └── proxmox.caddy
│   └── public/root.crt           the root certificate, served at http://ca.home.internal
├── kontor/                       one folder per app: compose files, .env, config folders
│   ├── compose.yml ...
│   └── compose.proxy.yml         (apps from Git) puts the app on the proxy network
├── jellyfin/
├── .meta/<app>.env               what ops-app remembers: Git URL, branch, port, last good commit
└── .keys/<app>                   deploy keys for private repos (root only)

/srv/data/...                     big files (media, photos), on the second disk
/srv/backups/<app>/               nightly app backups
/etc/ops-app.env                  ops-app's settings (APPS_DIR, APPS_DOMAIN, PROXY_SUBNET...)
/usr/local/bin/ops-app            the command (a bash script: apps/ops-app in this repo)
/usr/local/share/ops-app/templates/   the templates (apps/templates/ in this repo)
```

Caddy sees `conf/` as `/etc/caddy` inside its container (mounted read-only), so
`/srv/apps/_proxy/conf/sites/jellyfin.caddy` on the VM is
`/etc/caddy/sites/jellyfin.caddy` for Caddy.

## The main Caddyfile

`/srv/apps/_proxy/conf/Caddyfile`, written by `modules/85-app-proxy.sh`. You never edit
it; ops-app adds apps as separate files. With comments added:

```caddy
{
	local_certs                      # sign every certificate with Caddy's own CA (no Let's Encrypt)
}

# A reusable snippet. Every site block below says "import secure".
(secure) {
	@outsiders not remote_ip {$PROXY_ALLOW_FROM}   # LAN + Tailscale, from .env
	respond @outsiders "Forbidden" 403             # anyone else: 403, whatever they ask for
	header {
		-Server                                    # don't advertise "Caddy"
		X-Content-Type-Options nosniff
		Referrer-Policy strict-origin-when-cross-origin
	}
	encode zstd gzip                               # compress responses
}

# The catch-all: any *.home.internal name that has no file in sites/.
*.{$APPS_DOMAIN} {
	import secure
	respond "No app is set up at {host}. See: ops-app list" 404
}

# The certificate download page (plain http on purpose: a device that doesn't
# trust the certificate yet can still open it).
http://ca.{$APPS_DOMAIN} {
	import secure
	root * /srv/public
	file_server
}

# Pull in every app's file.
import /etc/caddy/sites/*.caddy
```

`{$APPS_DOMAIN}` and `{$PROXY_ALLOW_FROM}` are read from the container's environment
(`_proxy/.env`). A specific name like `jellyfin.home.internal` always wins over the
`*.home.internal` catch-all, whatever the order in the file.

## One file per app: sites/*.caddy

Each name is one small file. ops-app writes it; this is all of it.

**An app in Docker** (`ops-app new jellyfin --template jellyfin`, or `deploy`):
```caddy
# Managed by ops-app. Remove with: ops-app unroute jellyfin
jellyfin.home.internal {
	import secure
	reverse_proxy jellyfin:8096
}
```

**Something outside Docker over plain http** (`ops-app route adguard 192.168.1.2:80`):
```caddy
# Managed by ops-app. Remove with: ops-app unroute adguard
adguard.home.internal {
	import secure
	reverse_proxy 192.168.1.2:80
}
```

**Something with its own self-signed https** (`ops-app route proxmox https://192.168.1.100:8006 --insecure`):
```caddy
# Managed by ops-app. Remove with: ops-app unroute proxmox
proxmox.home.internal {
	import secure
	reverse_proxy https://192.168.1.100:8006 {
		transport http {
			tls_insecure_skip_verify     # Proxmox's own certificate isn't trusted; that's what --insecure means
		}
	}
}
```
Your browser still gets a proper certificate from Caddy. Only the short hop from Caddy
to Proxmox skips the check, inside your own network.

**With extra lines from a template.** A template can ship a `site.caddy` that's added
inside the block. Nextcloud's:
```caddy
nextcloud.home.internal {
	import secure
	redir /.well-known/carddav /remote.php/dav 301      # phones find contacts...
	redir /.well-known/caldav /remote.php/dav 301       # ...and calendars
	header Strict-Transport-Security "max-age=15552000"
	reverse_proxy nextcloud:80
}
```

The code that writes these, from `apps/ops-app` (`write_route`):
```bash
{
  echo "# Managed by ops-app. Remove with: ops-app unroute $name"
  echo "$(host_of "$name") {"                          # e.g. jellyfin.home.internal {
  echo "	import secure"
  [[ -n "$extra" && -f "$extra" ]] && sed 's/^/	/' "$extra"   # the template's site.caddy
  if (( insecure )); then
    printf '\treverse_proxy %s {\n\t\ttransport http {\n\t\t\ttls_insecure_skip_verify\n\t\t}\n\t}\n' "$up"
  else
    printf '\treverse_proxy %s\n' "$up"
  fi
  echo "}"
} > "$tmp"
```

## How Caddy reaches a container: the proxy network

`reverse_proxy jellyfin:8096` only works if Caddy can find a container called `jellyfin`.
That's the job of a shared Docker network named **`proxy`** (subnet `172.30.0.0/24`):

- Caddy is on it.
- Every app's **web** container joins it, under the app's name as an **alias**.
- Docker runs a small DNS server on that network, so `jellyfin` resolves to the right
  container's address, which may change every time it restarts. The name doesn't.

**In a template**, it's in the compose file directly (`apps/templates/jellyfin/compose.yml`):
```yaml
services:
  app:
    image: jellyfin/jellyfin:latest
    networks:
      default: {}              # its private network (to its own database etc.)
      proxy:
        aliases: [jellyfin]    # the name Caddy uses: {{NAME}} in the template
networks:
  proxy:
    external: true             # made once by the app-proxy module, shared by all apps
```

**For an app from Git** (Kontor), ops-app doesn't touch your compose files. It writes a
small extra file, `compose.proxy.yml`:
```yaml
# Written by ops-app: puts 'kontor' on the shared 'proxy' network, reachable as 'kontor'.
services:
  kontor:                      # Kontor's web service (ops-app picks it from the compose file)
    networks:
      default: {}
      proxy:
        aliases: [kontor]
networks:
  proxy:
    external: true
```
and adds it to `COMPOSE_FILE` in the app's `.env`, so plain `docker compose` loads both:
```
COMPOSE_FILE=docker-compose.prod.yml:compose.proxy.yml
```

**Databases stay off it.** In Nextcloud's and Immich's templates, only the web container
joins `proxy`; `db` and `redis` are on the app's private `default` network. Caddy and the
other apps can't reach them. (The flip side: every app on `proxy` can reach every other
app's *web* container. Fine for your own apps; see ideas.md for the stricter option.)

**No ports on apps.** No app container has `ports:`. Nothing but Caddy is reachable from
outside the VM, and two apps that both listen on 8080 inside never clash.

## What ops-app route does, step by step

`sudo ops-app route nas 192.168.1.60:5000`:

1. **Keep a copy** of `sites/nas.caddy` if it already exists (in case this is a change).
2. **Write the new file** to a temporary name, then move it into place (so Caddy never
   sees a half-written file).
3. **Ask Caddy if the whole config is valid** (`caddy validate`). If not, **put the old
   file back** (or delete the new one) and stop. The running Caddy was never touched.
4. **Reload Caddy** (`caddy reload`): a graceful swap, no dropped connections.
5. **Update the dashboard** (if you have one): the tile appears.

The code (`apply_config` in `apps/ops-app`):
```bash
if ! out="$(docker exec caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile 2>&1)"; then
  if [[ -n "$bak" ]]; then mv -f "$bak" "$f"; else rm -f "$f"; fi    # undo
  die "Caddy rejected the change, so it was undone (nothing else changed)."
fi
[[ -n "$bak" ]] && rm -f "$bak"
docker exec caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
```

`new`, `deploy` and `adopt` use the same `write_route` at the end, with the container's
name and port (`jellyfin:8096`). Certificates come by themselves, on the first visit to
the new name.

## What ops-app unroute does

`sudo ops-app unroute nas` removes the **name**, and only the name:

1. Moves `sites/nas.caddy` aside.
2. Validates the config without it; if Caddy complains, puts it back and stops.
3. Reloads Caddy. `https://nas.home.internal` now gets the catch-all 404.
4. Removes the dashboard tile.

The app itself (if it's a container) **keeps running**; it just has no name. Typical uses:
renaming (`unroute` the old name, `route` or redeploy with the new one), or taking
something offline without deleting it.

```bash
sudo ops-app unroute nas           # name gone, NAS untouched
sudo ops-app down jellyfin         # app stopped, name stays (visitors get 502)
sudo ops-app remove kavita --yes   # everything: backup, containers, volumes, name, folder
```

## Certificates: Caddy's own authority

`local_certs` in the Caddyfile makes Caddy a small **certificate authority** (CA):

- On first start it creates a **root** certificate (valid for years) and keeps it in its
  `caddy-data` volume. That root is what you install on your devices.
- For each name, on its first visit, Caddy signs a short-lived certificate with it and
  renews it by itself. Nothing reaches the internet; no domain needed.
- The app-proxy module copies the root to `_proxy/public/root.crt`, served at
  `http://ca.home.internal`. `ops-app ca` shows its fingerprint to compare with.

The CA's private key is in `caddy-data` and in your backups: whoever has it can make
certificates your devices trust, so the backups stay root-only.
Prefer real certificates and no installing? A domain on Cloudflare and `PROXY_TLS=cloudflare`:
Caddy then gets Let's Encrypt certificates through a DNS challenge, still without
exposing anything.

## Who may connect

`PROXY_ALLOW_FROM` (default `private_ranges 100.64.0.0/10`) = your home network ranges
plus Tailscale. The `(secure)` snippet answers **403** to anyone else, on every name.
Even if a port were forwarded on the router by mistake, the internet gets nothing but 403.

The Caddy container itself is locked down (`apps/proxy/compose.yml`): read-only
filesystem, all Linux capabilities dropped except binding ports 80/443, no privilege
escalation.

## Try it yourself

On the apps VM:

```bash
ls /srv/apps/_proxy/conf/sites/                 # one file per name
cat /srv/apps/_proxy/conf/sites/kontor.caddy    # what a route looks like

docker network inspect proxy -f '{{range .Containers}}{{.Name}} {{end}}'
                                                # who's on the proxy network

docker exec caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
                                                # is the config valid?

docker exec caddy wget -qO- http://jellyfin:8096/health
                                                # can Caddy reach the app by name?
docker logs caddy --tail 20                     # Caddy's own log
```

From your laptop:
```bash
curl -sI https://nothing.home.internal | head -1      # 404: no app with that name
curl -sI https://kontor.home.internal  | head -1      # 200 (or a redirect to the login)
curl -v https://kontor.home.internal 2>&1 | grep -E "issuer|subject:"
                                                      # issuer: Caddy Local Authority
```

**A route by hand**, to see there's no magic. It does what `ops-app route` does, minus
the safety net, so use ops-app for real ones:
```bash
sudo tee /srv/apps/_proxy/conf/sites/test.caddy <<'EOF'
test.home.internal {
	import secure
	respond "Hello from Caddy" 200
}
EOF
docker exec caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile &&
docker exec caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
curl https://test.home.internal                        # Hello from Caddy
sudo ops-app unroute test                              # ops-app can remove it like any other
```
