# Tailscale

[Tailscale](https://tailscale.com) puts your laptop, phone and servers on a private network (a "tailnet"). Every device gets a stable private IP (`100.x.y.z`) and a name like `acme-web`. That lets you:

- SSH into servers **without exposing port 22 to the internet**
- reach private things (databases, admin panels, Grafana) without opening ports
- keep working when your own IP changes, with no security group edits

The free Personal plan is enough to start.

## 1. One-time: your own devices

1. Sign up at [login.tailscale.com](https://login.tailscale.com).
2. Install Tailscale on your laptop (and phone) and log in: [tailscale.com/download](https://tailscale.com/download).

## 2. Add a server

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

**In an LXC**, Tailscale needs the Proxmox host's `/dev/net/tun` passed in. Machines made
by `ops` get it automatically when Tailscale is on, also when you turn it on later in the
machine's own settings file and then use **Machines → Update** (or
`proxmox/new-machine.sh --refresh <id>`), which restarts the container once. Without it,
the module stops and says what to add.

**Key expiry, subnet routes and split DNS without the admin console.** Key expiry must be
turned off for a server, a subnet router's routes (`TAILSCALE_ADVERTISE_ROUTES`) must be
approved, and split DNS (`TAILSCALE_SPLIT_DNS`, e.g. `"home.internal=192.168.1.2"`) must be
set in the admin console. With an **OAuth client** the module does all three, and the client
doesn't expire, so make it once and keep the secret in your password manager:

1. Admin console → **Settings → OAuth clients → Generate OAuth client**, with these scopes, all
   **Write**: **Devices → Core** (it asks for a tag; pick any you own, e.g. `tag:server`),
   **Devices → Routes**, and **DNS**.
2. Put the client ID in the machine's settings: `TAILSCALE_OAUTH_CLIENT_ID=k…`.
3. Pass the secret at run time like the auth key:
   `sudo TAILSCALE_OAUTH_CLIENT_SECRET=tskey-client-xxxx ./bootstrap.sh … --only tailscale`.

The module trades the client for an access token that lasts an hour and uses it for the three
steps. Don't save the secret on the server: it can change every device in the tailnet. An
**API key** also works (**Settings → Keys → Generate API key**, `TAILSCALE_API_KEY=tskey-api-xxxx`),
but it expires after 1–90 days. With neither, the module prints what to click.

## 3. Use it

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

## Tailscale SSH (optional)

With `TAILSCALE_SSH=yes` (or `tailscale up --ssh`), Tailscale handles SSH that arrives over the tailnet. It checks **your Tailscale identity** instead of an SSH key, and the tailnet's access policy decides who may log in as which user. Normal sshd with keys keeps working alongside it.

Your tailnet's default policy may ask you to re-authenticate in the browser now and then ("check mode"). You can change that in the admin console under **Access controls**.

## Close public SSH (optional, recommended once it works)

When you can reliably SSH over Tailscale, you can stop exposing SSH to the internet entirely:

1. **Test first:** `ssh ubuntu@acme-web` from your laptop over Tailscale.
2. Set `TAILSCALE_SSH_ONLY=yes` and run `sudo ./bootstrap.sh -c clients/acme.env --only firewall`. This removes the public SSH rules from UFW. Your current session stays connected.
3. In the **EC2 security group**, delete the SSH (22) inbound rule. Port 22 is now closed to the internet; HTTP/HTTPS stay public.

Safety: the firewall only closes public SSH **while Tailscale is connected**. If Tailscale is logged out or stopped when the firewall module runs, public SSH stays open and you get a warning. If you ever get locked out anyway, use the AWS console: **EC2 Instance Connect** (only if the security group still allows it) or the **EC2 Serial Console**.

## Notes

- **No security group change needed** to *use* Tailscale. It connects outbound. Optionally allow inbound **UDP 41641** in the security group so devices connect directly instead of through a relay, which is faster. UFW already allows it.
- **Private services:** bind a database or admin panel to the Tailscale IP or `127.0.0.1`, never `0.0.0.0`. Then it's reachable only over the tailnet, e.g. `psql -h acme-web`.
- **Per-client separation:** one tailnet with tags (`tag:acme`) and access rules is usually enough. A separate tailnet per client is cleaner if the client will own it later.
- **Remove a server:** `sudo tailscale logout`, then delete it under **Machines** in the admin console.
