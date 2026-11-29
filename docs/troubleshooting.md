# Troubleshooting

| Problem | Fix |
|---|---|
| `Could not get lock /var/lib/dpkg/lock` | Shouldn't happen (apt waits up to 10 min). On first boot, unattended-upgrades may be running; wait and re-run |
| Module failed halfway | Fix the cause and re-run `bootstrap.sh`. Finished modules are skipped quickly |
| A tool is missing after install | Run **Audit & fix**: the **Tools** section says why each tool failed, and Enter reinstalls it. See [Did every tool install?](modules.md#did-every-tool-install-checks-reasons-and-fixes) |
| certbot failed | DNS not pointing to the server yet, or port 80 closed in the security group |
| Can't reach the site on port 80/443 | Check the security group first, then `sudo ufw status`, then `sudo ss -tlnp` |
| `ec2-launch.sh`: SSH never comes up | Your IP changed since the security group was created. Update the SSH rule or pass `--ssh-cidr` |
| Full log | `/var/log/ops-bootstrap.log` |
