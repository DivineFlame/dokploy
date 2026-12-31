# Dokploy on AWS EC2

One script that creates an EC2 server with [Dokploy](https://dokploy.com) installed, and one that removes it again.

## Launch

In the AWS console, open **CloudShell** (the `>_` icon at the top), then run:

```bash
git clone https://github.com/DivineFlame/dokploy.git
bash dokploy/launch-ec2.sh
```

It takes about 5 minutes and ends with the Dokploy address, `http://<ip>:3000`. Open it straight away and create the admin account. The first person to open the page becomes the admin.

What it creates, all named `dokploy`:

| Part | Detail |
|---|---|
| Server | Ubuntu 24.04, `m7i.xlarge` (4 vCPU, 16 GB RAM, Intel), 80 GB encrypted gp3 disk |
| Firewall | 80 and 443 open to all, 3000 (dashboard) open to all until you close it, 22 (SSH) only from where you ran the script. For M4Avatar calls also 3478 UDP+TCP, 49152-49200 UDP and 50000-50099 UDP |
| Fixed IP | an Elastic IP, so the address survives restarts |
| Key pair | `dokploy-key.pem` in the folder you ran it from. Download it from CloudShell (Actions, Download file) and keep it safe |

The details are saved to `dokploy.env`.

Running the script again is safe. It finds what it made before and only fills in what is missing, so it never creates a second server.

### Change the defaults

```bash
NAME=dokploy-test TYPE=m7i.2xlarge DISK=120 REGION=ap-south-1 bash dokploy/launch-ec2.sh
```

| Variable | Default | Meaning |
|---|---|---|
| `REGION` | `ap-south-1` (Mumbai) | AWS region |
| `NAME` | `dokploy` | Name of every part; use a new name for a second server |
| `TYPE` | `m7i.xlarge` | Server size. Checked against the region first; ARM types such as `m7g` get the ARM Ubuntu image. Dokploy needs at least 2 GB RAM. |
| `DISK` | `80` | Disk in GB (at least 30) |
| `SSH_CIDR` | your current address | Who may SSH in, e.g. `1.2.3.4/32` |
| `OPEN_DASHBOARD` | `yes` | Open port 3000 to everyone |
| `OPEN_M4AVATAR` | `yes` | Open the call ports [M4Avatar](https://github.com/DivineFlame/M4Avatar/blob/main/deploy/dokploy/README.md) needs; `no` for a plain Dokploy server |
| `WAIT_MINUTES` | `15` | How long to wait for Dokploy to answer |

## M4Avatar on this server

Once Dokploy is ready, follow [M4Avatar's Dokploy steps](https://github.com/DivineFlame/M4Avatar/blob/main/deploy/dokploy/README.md). The call ports are already open.

## After launch

1. **Domain:** with no DNS setup, `<ip-with-dashes>.sslip.io` points at the server (for example `13-200-1-2.sslip.io`). In Dokploy, go to Settings, Web Server, and set it as the domain with HTTPS.
2. **Close the dashboard port** once HTTPS works. The script prints the exact command.
3. **SSH:** `ssh -i dokploy-key.pem ubuntu@<ip>`. CloudShell's address can change between sessions. If SSH stops connecting, run the script again to open port 22 to the new address.

If Dokploy does not answer, read the install log:

```bash
ssh -i dokploy-key.pem ubuntu@<ip> 'sudo tail -60 /var/log/cloud-init-output.log'
```

## Remove

```bash
bash dokploy/destroy-ec2.sh
```

It lists what it will delete and asks you to type the name to confirm. This deletes the server, its disk with all data, the fixed IP, the firewall and the key pair.

## Cost

The server and its disk are billed for every hour they exist, even when idle. A fixed IP is billed too. Check current prices on the [EC2 pricing page](https://aws.amazon.com/ec2/pricing/on-demand/) for your region.
