# Alerts on your phone

Nightly backups fail quietly: a full disk or an unplugged USB drive, and you find out on the
day you need the backup. The `alerts` module sends a message to your phone when something
fails while nobody's looking. It uses [ntfy](https://ntfy.sh): a free app, no account needed.

You get a message when:

- the nightly **app backups** fail (`ops-app-backup`)
- the nightly **encrypted copy** elsewhere fails (`ops-restic`)
- an **automatic app update** fails and went back ([apps.md](homelab/apps.md#update-by-itself-when-you-push))
- the daily **audit** finds a problem it didn't find the day before (only what FAILs, not warnings),
  and once more when nothing fails any more

No news means nothing new failed. A machine that's off or offline can't send anything, so this
doesn't tell you that a whole machine is down.

## Set it up

1. Install the **ntfy** app (Android, iPhone), or open [ntfy.sh/app](https://ntfy.sh/app).
2. Make a topic name nobody can guess, and subscribe to it in the app:
   ```bash
   echo "home-$(openssl rand -hex 8)"
   ```
3. On each machine to watch, add to its settings (`/opt/ops-scripts/clients/<name>.env`):
   ```bash
   ENABLE_ALERTS=yes
   ALERTS_URL=https://ntfy.sh/home-4f1c...      # your topic
   ```
4. Run the module, and send yourself a test:
   ```bash
   sudo /opt/ops-scripts/bootstrap.sh -c /opt/ops-scripts/clients/<name>.env --only alerts
   sudo ops-alert test
   ```

Or in the UI: **Guided setup**, tick `alerts`. Several machines can share one topic: each message
starts with the machine's name.

| Setting | Default | What |
|---|---|---|
| `ALERTS_URL` | empty | The topic's address: `https://<server>/<topic>` |
| `ALERTS_TOKEN` | empty | An ntfy access token (`tk_…`), for a topic that needs a login. Kept after the first run. A **secret** |
| `ALERTS_AUDIT_TIME` | `08:00` | When the daily audit runs. `off` = only failed nightly jobs |

## Who can read the messages

On the public ntfy.sh server, **anyone who knows the topic's name can read it**, and the server
sees the text. So the name works like a password: long, random, not shared. Messages hold the
machine's name, what failed, and the `FAIL` and `How to fix` lines, never the whole log. To keep
them at home, run your own ntfy (it's one Docker image) and use its address, with a token:

```bash
sudo ops-app new ntfy --image binwiederhier/ntfy --port 80
```

It then needs `command: serve` and a volume in its `compose.yml`
([its docs](https://docs.ntfy.sh/install/#docker)). Two catches: a server on the apps VM can't
tell you when that VM has trouble, and each machine that sends must trust Caddy's root
certificate (`ops-app ca`).

## The command

```bash
sudo ops-alert test                            # a test message
sudo ops-alert send "Backup done" "All good"   # your own, from a script or cron job
sudo ops-alert audit                           # the daily audit, now
sudo ops-alert status                          # how the last message went, and the next audit
```

To watch another systemd job of yours, add this to it (`sudo systemctl edit <job>.service`):

```ini
[Unit]
OnFailure=ops-alert@%N.service
```

**Audit & fix** has an **Alerts** section: it warns until a first message was sent, and fails when
the last one couldn't be. Nothing arrives though it says sent? The app isn't subscribed to exactly
the topic in `ALERTS_URL`: `sudo cat /etc/ops-alert/env` shows it.
