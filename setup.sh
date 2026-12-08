#!/bin/bash
# Sets up the VPN droplet: updates, swap, firewall, Headscale and Caddy with this repository's
# configuration files.
# Run as root on a fresh Ubuntu 24.04 droplet, from a checkout of this repository
# (`sudo ./setup.sh`) or with nothing checked out (`curl -fsSL <raw url>/setup.sh | sudo bash`;
# the config is then downloaded from the same place). Safe to run again: every step checks
# what is there first.
#
#   ADMIN_PASSWORD=... ./setup.sh   sets the sudo password of the login "robotont", which the script
#                                   creates with root's ssh keys, sudo and the headscale group, so
#                                   that root is not used afterwards (ssh by key only, sudo by password)
set -euo pipefail

HEADSCALE_VERSION="${HEADSCALE_VERSION:-0.29.8}"
ADMIN_USER="${ADMIN_USER:-robotont}"
REPO_RAW="${REPO_RAW:-https://raw.githubusercontent.com/robotont/robotont-cloud/main}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || true)"
export DEBIAN_FRONTEND=noninteractive

say() { echo "setup: $*"; }
[ "$(id -u)" -eq 0 ] || { echo "setup: run as root" >&2; exit 1; }

# --- 1. updates --------------------------------------------------------------------------
say "updates"
apt-get update -q
apt-get -y -q upgrade
apt-get -y -q install curl ufw caddy

# --- 2. swap: 1 GB, so that 512 MB never runs out during an upgrade ------------------------
if [ ! -f /swapfile ]; then
  say "swap file"
  fallocate -l 1G /swapfile && chmod 600 /swapfile && mkswap -q /swapfile
fi
grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
swapon --show | grep -q /swapfile || swapon /swapfile

# --- 3. firewall: ssh, HTTP and HTTPS -------------------------------------------------------
say "firewall"
ufw default deny incoming > /dev/null
ufw default allow outgoing > /dev/null
ufw allow 22/tcp > /dev/null
ufw allow 80/tcp > /dev/null
ufw allow 443/tcp > /dev/null
ufw --force enable > /dev/null

# --- 4. headscale ------------------------------------------------------------------------
if ! dpkg -s headscale 2>/dev/null | grep -q "^Version: ${HEADSCALE_VERSION}"; then
  say "headscale ${HEADSCALE_VERSION}"
  arch=$(dpkg --print-architecture)
  curl -fsSL -o /tmp/headscale.deb \
    "https://github.com/juanfont/headscale/releases/download/v${HEADSCALE_VERSION}/headscale_${HEADSCALE_VERSION}_linux_${arch}.deb"
  apt-get -y -q install /tmp/headscale.deb
  rm -f /tmp/headscale.deb
fi
if [ -n "$HERE" ] && [ -f "$HERE/headscale/config.yaml" ]; then
  install -m 0644 -o root -g root "$HERE/headscale/config.yaml" /etc/headscale/config.yaml
else
  curl -fsSL -o /etc/headscale/config.yaml "$REPO_RAW/headscale/config.yaml"
fi
systemctl enable -q headscale
systemctl restart headscale
sleep 2
say "headscale: $(systemctl is-active headscale)"

# --- 5. the administrator login: ssh by key only, sudo by password ------------------------
if ! id "$ADMIN_USER" > /dev/null 2>&1; then
  say "user $ADMIN_USER"
  adduser --disabled-password --gecos "" "$ADMIN_USER" > /dev/null
  install -d -m 0700 -o "$ADMIN_USER" -g "$ADMIN_USER" "/home/$ADMIN_USER/.ssh"
  install -m 0600 -o "$ADMIN_USER" -g "$ADMIN_USER" /root/.ssh/authorized_keys "/home/$ADMIN_USER/.ssh/authorized_keys"
fi
usermod -aG sudo,headscale "$ADMIN_USER"
rm -f "/etc/sudoers.d/$ADMIN_USER"              # sudo asks for the password
if [ -n "${ADMIN_PASSWORD:-}" ]; then
  echo "$ADMIN_USER:$ADMIN_PASSWORD" | chpasswd
fi
printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin prohibit-password\n' > /etc/ssh/sshd_config.d/robotont.conf
systemctl reload ssh

# --- 6. caddy: certificates for every name, the VPN name goes to headscale ---------------
say "caddy"
if [ -n "$HERE" ] && [ -f "$HERE/caddy/Caddyfile" ]; then
  install -m 0644 -o root -g root "$HERE/caddy/Caddyfile" /etc/caddy/Caddyfile
else
  curl -fsSL -o /etc/caddy/Caddyfile "$REPO_RAW/caddy/Caddyfile"
fi
caddy validate --config /etc/caddy/Caddyfile > /dev/null
systemctl enable -q caddy
systemctl restart caddy
sleep 2
say "caddy: $(systemctl is-active caddy)"

say "done. Check: curl $(awk '/^server_url:/ {print $2}' /etc/headscale/config.yaml)/health"
