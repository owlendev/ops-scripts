# Security notes and audit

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


## Containers on Proxmox

UFW may not run inside an unprivileged LXC. For containers made by `ops`, `proxmox/new-machine.sh`
also sets up the **Proxmox firewall** for the container with the same ports the machine's
settings open: `SSH_PORT` (from `SSH_ALLOW_FROM` only, if set), HTTP/HTTPS
(`FIREWALL_ALLOW_HTTP/HTTPS`), DNS and the web UI on an AdGuard machine, Tailscale's
41641/udp, `FIREWALL_EXTRA_PORTS`, and ping. Everything else coming in is dropped. Its rules carry
an `ops-scripts` comment and are replaced on every **Update**; rules you add yourself are kept.
On an AdGuard machine with a fixed IPv6 address (`ADGUARD_IPV6`), it also lets the container send
router advertisements (the firewall's `radv` option), so devices learn how to reach that address.

They only apply while the firewall is on for the whole datacenter (**Datacenter → Firewall →
Options → Firewall: Yes**). Proxmox then still allows its web UI (8006) and SSH from your LAN.

## Audit

`checks/audit.sh` is read-only. It reports PASS / WARN / FAIL for:

- pending (security) updates, reboot required, unattended upgrades, clock sync, disk usage
- effective sshd settings (root login, password login, X11)
- extra UID-0 accounts and accounts with empty passwords
- UFW status and rules, fail2ban status and current bans
- every port listening on a non-localhost address, with the process name, and rpcbind (port 111) exposed
- Docker containers publishing ports that UFW doesn't allow (Docker bypasses UFW). Ports UFW allows anyway, like 80/443 on a reverse proxy, are fine.
- Docker's storage: container logs have size limits, the build cache has a cap (not only `defaultKeepStorage`), and it isn't well over that cap (1.5×). Only reports; cleaning is [`checks/clean.sh`](commands.md#checkscleansh-free-disk-space)
- nginx version hiding
- the app proxy (where it runs): Caddy running with a valid config, no other container publishing ports, the root certificate exported for `http://ca.<domain>`
- AdGuard Home (where it runs): the service is up, it answers DNS on port 53, the local names ops-scripts set (`ADGUARD_REWRITES`) answer with the right address, the fixed IPv6 address (`ADGUARD_IPV6`) is up, announced and answering, the DNS server your router announces over IPv6 knows the local names too, and on a second DNS server, that copying from the first one runs
- encrypted copies elsewhere (where the `restic` module runs): the last copy worked and is under 36 hours old, the nightly timer is on, and a restore drill (`ops-restic test-restore`) worked in the last 6 months
- app backups (where the app proxy runs): the nightly run worked, every app has a backup under 36 hours old, and no automatic update is stuck on a broken version
- whether Tailscale is connected
- the CLI and dev tools the modules installed are still there and run
- whether IMDSv2 is enforced (on EC2)

Every problem that can be fixed automatically comes with a fix. Apply it from **Audit & fix** in `./ops` with Enter, or by hand with the `sudo checks/fix.sh …` command printed under it. See [Audit & fix](ops-ui.md#audit--fix).

It runs automatically at the end of `bootstrap.sh`. Run it any time:

```bash
sudo /opt/ops-scripts/checks/audit.sh
```

It exits with code `1` if anything FAILs, so you can use it in scripts and CI.
