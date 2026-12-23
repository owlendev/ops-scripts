# Troubleshooting

| Problem | Fix |
|---|---|
| `Could not get lock /var/lib/dpkg/lock` | Shouldn't happen (apt waits up to 10 min). On first boot, unattended-upgrades may be running; wait and re-run |
| Module failed halfway | Fix the cause and re-run `bootstrap.sh`. Finished modules are skipped quickly |
| A tool is missing after install | Run **Audit & fix**: the **Tools** section says why each tool failed, and Enter reinstalls it. See [Did every tool install?](modules.md#did-every-tool-install-checks-reasons-and-fixes) |
| certbot failed | DNS not pointing to the server yet, or port 80 closed in the security group |
| Can't reach the site on port 80/443 | Check the security group first, then `sudo ufw status`, then `sudo ss -tlnp` |
| `ec2-launch.sh`: SSH never comes up | Your IP changed since the security group was created. Update the SSH rule or pass `--ssh-cidr` |
| An app's certificate is valid for only a day | Normal with `PROXY_TLS=internal`: Caddy gives each app a certificate for ~12 hours and renews it by itself. What you install on each device is the **root** from `http://ca.<domain>`, which lasts 10 years. See `ops-app ca` |
| The browser warns about an app's certificate | The root isn't installed on that device (or Firefox, which keeps its own list): install it from `http://ca.<domain>` |
| Local names (`*.home.internal`) fail now and then (`DNS_PROBE_...`) | Usually the router announcing its own DNS over IPv6. Run the audit on the AdGuard machine: the **AdGuard** section says which server the router announces and what to set instead: AdGuard's fixed IPv6 address `fd53::53` (`ADGUARD_IPV6`) |
| "Another ops-app job is running; waiting" | Normal: a backup, update or restore is busy, and they run one at a time. See it with `ps aux \| grep ops-app` |
| No alerts arrive | `sudo ops-alert test`, then `sudo ops-alert status`. Sent, but nothing on the phone: the app is subscribed to another topic. See [Alerts](alerts.md) |
| Full log | `/var/log/ops-bootstrap.log` |
