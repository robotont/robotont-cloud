# robotont-cloud

The cloud part of the Robotont fleet: one small server on DigitalOcean that runs the VPN
control server. Robots, laptops and the management host join that VPN and reach each other by
name from any network. This repository holds the state of that server and the steps to set it
up. The jobs that manage the robots live in
[robotont-management](https://github.com/robotont/robotont-management).

## The machine

| | |
|---|---|
| Provider | DigitalOcean, droplet |
| Name | `cloud` |
| Size | 1 vCPU, 512 MB, the smallest; Headscale needs a few tens of MB |
| Image | Ubuntu 24.04 LTS |
| Public names | `vpn.robotont.eu` (the VPN); the machine itself answers as `robotont.eu` (ssh) |
| Runs | Caddy on 80 and 443 with the certificates from Let's Encrypt; Headscale behind it |
| Open ports | 22 (ssh), 80 and 443 (Caddy) |

Nothing else runs on it. The robots' traffic never passes through it: Headscale only tells
the devices where the others are. Caddy also answers `robotont.eu` and `www.robotont.eu`
with a redirect to `https://robotont.ut.ee`, the project's web site at the university.

## 1. Domain and DNS

`robotont.eu` is the fleet's domain. Its DNS zone lives in DigitalOcean (Networking, Domains),
so that the records of the cloud machines sit next to them.

At the registrar of the domain, set the nameservers to:

```
ns1.digitalocean.com
ns2.digitalocean.com
ns3.digitalocean.com
```

If the domain has DNSSEC switched on at the registrar, switch it off first; a domain with
DNSSEC cannot move to nameservers that do not hold its keys. The change takes up to a day to
spread.

In the DigitalOcean zone, three records, all with the droplet's public address:

| Type | Name | For |
|---|---|---|
| A | `vpn` | the VPN (Headscale behind Caddy) |
| A | `@` | the redirect of `robotont.eu` |
| A | `www` | the redirect of `www.robotont.eu` |

Until the nameservers have changed, the droplet can be tested by its public address.

## 2. Create the droplet

In DigitalOcean: Create, Droplets. Region close to Estonia (Amsterdam or Frankfurt), Ubuntu
24.04, the smallest size, your ssh key as the login, hostname `cloud`.

Steps 3 to 6 below are what `setup.sh` does. Paste the content of `cloud-init.yaml` into the
"User data" field when creating the droplet, and they run by themselves at the first boot; or
run the script on an existing droplet:

```
ssh root@<droplet>
curl -fsSL https://raw.githubusercontent.com/robotont/robotont-cloud/main/setup.sh | ADMIN_PASSWORD=<password> bash
```

The script creates the login `robotont` with root's ssh keys, in the `sudo` and `headscale`
groups, and gives it that password for sudo. From then on, work as `robotont`: ssh with your
key, `sudo` with the password; root is not used. The script can be run again at any time; it
only changes what differs.

## 3. Firewall

Two layers, same rules. In DigitalOcean (Networking, Firewalls) create a firewall for the
droplet:

| Direction | Protocol | Port | Source |
|---|---|---|---|
| Inbound | TCP | 22 | your own addresses, or all until the VPN works |
| Inbound | TCP | 80 | all |
| Inbound | TCP | 443 | all |
| Outbound | all | all | all |

And on the droplet itself:

```
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow 22/tcp
sudo ufw allow 80/tcp
sudo ufw allow 443/tcp
sudo ufw enable
```

Once your laptop is on the VPN, limit port 22 to your VPN address, so that ssh is not reachable
from the Internet at all.

## 4. First login

Updates and a swap file, so that 512 MB never runs out during an upgrade:

```
sudo apt update && sudo apt -y upgrade
sudo fallocate -l 1G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile && sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
```

## 5. Headscale

Install the package and this repository's configuration:

```
version=0.29.8
arch=$(dpkg --print-architecture)
curl -fL -o headscale.deb "https://github.com/juanfont/headscale/releases/download/v${version}/headscale_${version}_linux_${arch}.deb"
sudo apt install ./headscale.deb
sudo install -m 0644 -o root -g root headscale/config.yaml /etc/headscale/config.yaml
sudo systemctl enable --now headscale
```

Headscale listens on localhost only (port 8080, plain HTTP); Caddy, the next step, is the
front door.

### Administer

The Headscale command line talks to a socket owned by the `headscale` group; the login
`robotont` is a member, so `headscale users list` works without sudo.

## 6. Caddy

Caddy holds the HTTPS certificates of all three names, gets and renews them from Let's Encrypt
by itself (ports 80 and 443 must be open), passes `vpn.robotont.eu` on to Headscale, and
sends `robotont.eu` and `www.robotont.eu` to the project site.

```
sudo apt install caddy
sudo install -m 0644 -o root -g root caddy/Caddyfile /etc/caddy/Caddyfile
sudo systemctl enable --now caddy && sudo systemctl restart caddy
```

Caddy needs the names to resolve to the droplet before it can get the certificates (the first
minute after a restart may show errors in `journalctl -u caddy` until then). Check:

```
curl https://vpn.robotont.eu/health
curl -sI https://robotont.eu | head -2
```

The first answers `{"status":"pass"}`, the second `301` and `https://robotont.ut.ee/`.

## 7. Users and keys

A Headscale user owns devices. One per person for their laptop, and `robotont` for every
device of the fleet: the robots, the management host, CI runners.

```
headscale users create <person>
headscale users create robotont
headscale preauthkeys create --user <person id> --expiration 1h                              # one laptop, once
headscale preauthkeys create --user <robotont id> --reusable --expiration 1y --tags tag:robot
```

The key for `robotont` is a secret: it goes into `server/.env` of robotont-management, nowhere
else.

## 8. Join a device

On the device, with the Tailscale client installed:

```
sudo tailscale up --login-server https://vpn.robotont.eu --authkey <key>
```

Devices then reach each other by name: `ping robotont-7` works from any network.
`headscale nodes list` shows every device; `headscale nodes delete -i <id>` removes one.
The key commands take the user's numeric id, which `headscale users list` shows;
`headscale preauthkeys list` shows the keys and `headscale preauthkeys expire --id <id>` turns
one off (a joined device stays joined; keys cannot be deleted, only expired).
