# Getting started: prepare a server

**Supported servers:** Ubuntu 22.04 / 24.04 LTS (main target) and Debian 12, on amd64 or arm64. That covers AWS EC2 (including Graviton), Oracle Cloud (including Ampere), Lightsail, DigitalOcean and so on. Tested on Ubuntu 24.04.

**1. Create the server** in your cloud console. Open these ports in the cloud firewall (the AWS security group or OCI security list): **22** from your IP only, and **80/443** if it will serve a website. Then download its SSH key. See [EC2 key pairs](secrets.md#ec2-key-pairs) if you need a key.

**2. SSH in** as the default user. That's `ubuntu` on Ubuntu images (AWS and Oracle Cloud alike) and `admin` on Debian:

```bash
ssh -i ~/.ssh/client.pem ubuntu@203.0.113.10
```

**3. Get the repo and start the UI:**

```bash
sudo apt-get install -y git        # if git is missing
git clone https://github.com/owlendev/ops-scripts.git && cd ops-scripts
sudo ./ops
```

The first start downloads the UI (about 5 MB, [checksum-verified](ops-ui.md#how-ops-gets-the-ui)). After that it starts instantly.

**4. In the UI:**

1. **Guided setup**: the defaults are already ticked (updates, firewall, SSH keys only, fail2ban, auto updates…). Tick extras like Docker, nginx, Tailscale or dev tools, check the settings, then **Run**. Save the choices as a config file if you'll want the same setup again.
2. **Audit & fix**: confirm everything is green. Press Enter on anything that isn't.

> **Keep your SSH session open** while SSH hardening runs, and test a **new** login in a second terminal before you close it. The module protects you from lockouts (it refuses to disable passwords if no SSH key is installed), but a second window is the safety net.

**Later:** `cd ops-scripts && git pull && sudo ./ops`. The pull updates the scripts, and when the UI code changed too, `./ops` rebuilds the UI (or downloads the latest release) before starting it.


## Other ways to run it

The steps above (SSH in, `sudo ./ops`) covers most cases. These are for when you'd rather not clone on the server, or want no questions asked.

### A. From your laptop over SSH

This works for any server you can reach over SSH. It copies the repo (including the `bin/` you built locally) to `/opt/ops-scripts` and opens the UI there:

```bash
tools/push-and-run.sh -i ~/.ssh/acme.pem ubuntu@203.0.113.10
```

Add a client config to run it **unattended** instead, or add `-u` to open the UI with that config pre-filled:

```bash
tools/push-and-run.sh -i ~/.ssh/acme.pem -c clients/acme.env ubuntu@203.0.113.10      # unattended
tools/push-and-run.sh -i ~/.ssh/acme.pem -c clients/acme.env -u ubuntu@203.0.113.10   # UI, pre-filled
tools/push-and-run.sh -i key.pem ubuntu@host -- --only nginx                          # options for bootstrap.sh
```

### B. Unattended, with a config file

On the server, any option makes `bootstrap.sh` run without the UI:

```bash
sudo ./bootstrap.sh -c clients/acme.env            # run all modules enabled in the config
sudo ./bootstrap.sh --yes                          # run the defaults, no config, no UI
sudo ./bootstrap.sh --list                         # show modules and whether they're enabled
sudo ./bootstrap.sh --only firewall,ssh-hardening  # run just these (ignores ENABLE_* flags)
sudo ./bootstrap.sh --skip swap                    # run enabled modules except these
sudo ./modules/80-nginx.sh                         # run one module by itself
sudo SSH_PORT=2222 ./bootstrap.sh --only ssh-hardening   # override a setting from the environment
```

When it isn't run from a terminal (cron, cloud-init, CI), `bootstrap.sh` never opens the UI, even with no options.

Everything is logged to `/var/log/ops-bootstrap.log`.

### C. Launch + prepare a new EC2 instance in one command

Requirements on your machine: [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html) configured (`aws configure` or `AWS_PROFILE`), and an EC2 key pair with its `.pem` file.

```bash
# 1. Make a config for the client (clients/ is git-ignored)
mkdir -p clients
cp examples/web-server.env clients/acme.env
vim clients/acme.env

# 2. Launch and prepare
tools/ec2-launch.sh \
  --name acme-web \
  --key-name acme \
  --key-file ~/.ssh/acme.pem \
  --config clients/acme.env \
  --type t3.small \
  --region me-south-1 \
  --eip
```

This will:

1. Create a security group `acme-web-sg`: SSH only from **your current IP**, HTTP/HTTPS from anywhere.
2. Launch the latest official Ubuntu 24.04 AMI, with an encrypted gp3 disk and IMDSv2 required.
3. (`--eip`) Attach an Elastic IP so the IP doesn't change on stop/start. You need this for DNS.
4. Wait for SSH and for cloud-init to finish, then run `bootstrap.sh` with your config. You'll see the output live. Without `--config`, it opens the UI on the new instance instead.
5. Print the SSH command and the destroy command.

Use `--no-bootstrap` to only launch. Run `tools/ec2-launch.sh --help` for all options.


## Destroying an instance

```bash
tools/ec2-terminate.sh --name acme-web
```

This lists everything tagged `Name=acme-web` and `ManagedBy=ops-scripts` (the instance and its disk, the Elastic IP, and the `acme-web-sg` security group). It asks you to type the name to confirm, then deletes them. Add `--yes` to skip the prompt. It never touches resources it didn't create.
