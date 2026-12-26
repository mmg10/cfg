#!/bin/bash
# NICE DCV Setup - Ubuntu 26.04 (x86_64) - Console session (no GPU, compact)
#
# Boot flow:
#   1. This script runs on first boot (user data)
#   2. Instance reboots once
#   3. dcv-post-reboot.service runs post-reboot tasks

set -x
exec > >(tee /var/log/userdata.log) 2>&1

echo "[INFO] Starting user data setup at $(date)"

# Configuration
LISTEN_PORT=8443

# Bootstrap
export DEBIAN_FRONTEND=noninteractive

systemctl stop apt-daily.timer apt-daily-upgrade.timer
apt-get clean
apt-get update -q -o DPkg::Lock::Timeout=120
sleep 20
pkill apt || true
pkill dpkg || true
dpkg --configure -a
apt-get install -q -y wget tmux unzip tar curl sed git zsh xclip xsel rename tree aria2 btop jq timg


# ssh.sh
if sudo -H -u ubuntu bash -c 'cd ~ && wget -q -O ssh.sh https://raw.githubusercontent.com/mmg10/cfg/main/ssh.sh && bash ssh.sh && rm -rf ssh.sh'; then
    echo "[PASS] ssh.sh"
else
    echo "[FAIL] ssh.sh"
fi

# 01_zsh.sh
if sudo -H -u ubuntu bash -c 'cd ~ && wget -q -O 01_zsh.sh https://raw.githubusercontent.com/mmg10/cfg/main/01_zsh.sh && bash 01_zsh.sh && rm 01_zsh.sh'; then
    echo "[PASS] 01_zsh.sh"
else
    echo "[FAIL] 01_zsh.sh"
fi


# Virtual session creator (Ubuntu 26.04/Wayland supports DCV virtual sessions only)
cat > /usr/local/sbin/dcv-create-virtual-session.sh << 'SCRIPT_EOF'
#!/bin/bash
SESSION_ID=ubuntu
OWNER=ubuntu
# Wait up to ~3 min for dcvserver/GDM; re-check after creating because a
# session can be dropped while an old session launcher is still shutting down
has_session() { dcv list-sessions 2>/dev/null | grep -q "Session: '${SESSION_ID}'"; }
for i in $(seq 1 30); do
  if dcv list-sessions >/dev/null 2>&1; then
    if ! has_session; then
      dcv create-session --type virtual --owner "$OWNER" \
        --storage-root %home% "$SESSION_ID"
    fi
    sleep 5
    if has_session; then
      echo "DCV session '${SESSION_ID}' is running"
      exit 0
    fi
  else
    sleep 2
  fi
done
echo "Failed to create DCV session '${SESSION_ID}'" >&2
exit 1
SCRIPT_EOF
chmod 755 /usr/local/sbin/dcv-create-virtual-session.sh

# PartOf: a dcvserver restart drops sessions, so this unit restarts with it
cat > /etc/systemd/system/dcv-virtual-session.service << 'SCRIPT_EOF'
[Unit]
Description=Create DCV virtual session for ubuntu
After=dcvserver.service display-manager.service
Requires=dcvserver.service
PartOf=dcvserver.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/dcv-create-virtual-session.sh

[Install]
WantedBy=graphical.target
SCRIPT_EOF

# Systemd service units

cat > /etc/systemd/system/dcv-post-reboot.service << 'SCRIPT_EOF'
[Unit]
Description=Post install tasks
After=default.target network.target

[Service]
ExecStart=/bin/sh -c "/opt/dcv-post-reboot.sh 2>&1 | tee -a /var/log/install-sw.log"

[Install]
WantedBy=default.target
SCRIPT_EOF

# Post-reboot script (LISTEN_PORT baked in; runtime vars escaped with \$)
cat > /opt/dcv-post-reboot.sh << SCRIPT_EOF
#!/bin/bash
#export DEBIAN_FRONTEND=noninteractive

# UFW firewall rules
if (systemctl status ufw | grep -q Loaded); then
  ufw allow ${LISTEN_PORT}/tcp
  ufw allow ${LISTEN_PORT}/udp
  ufw allow https
  ufw allow http
fi

# Graphical target; DCV session is a virtual one (console sessions unsupported on Wayland)
systemctl set-default graphical.target && systemctl isolate graphical.target && sleep 2

systemctl enable dcvserver && systemctl restart dcvserver
systemctl enable dcv-virtual-session && systemctl restart dcv-virtual-session

rm -f /etc/systemd/system/dcv-post-reboot.service
rm -f \$0
systemctl daemon-reload
SCRIPT_EOF
chmod 755 /opt/dcv-post-reboot.sh

# Override systemd-networkd-wait-online timeout
mkdir -p /etc/systemd/system/systemd-networkd-wait-online.service.d
cat > /etc/systemd/system/systemd-networkd-wait-online.service.d/override.conf << 'SCRIPT_EOF'

[Service]
ExecStart=
ExecStart=/usr/lib/systemd/systemd-networkd-wait-online --timeout=3
SCRIPT_EOF

# Phase 1a: General software setup

cat > /root/install-sw.sh << 'SCRIPT_EOF'
#!/bin/bash
set -x
mkdir -p /tmp/cfn
cd /tmp/cfn
export DEBIAN_FRONTEND=noninteractive

# Set ubuntu password to 123
echo "ubuntu:123" | chpasswd

# Reduce networkd wait-online timeout
if (lsb_release -r -s | grep -q 26); then
  sed -i "s/systemd-networkd-wait-online$/& --timeout=3/g" \
    /usr/lib/systemd/system/systemd-networkd-wait-online.service
else
  rm -f /etc/systemd/system/systemd-networkd-wait-online.service.d/override.conf
fi
systemctl daemon-reload

rm -f $0
SCRIPT_EOF
chmod 740 /root/install-sw.sh
/root/install-sw.sh >> /var/log/install-sw.log 2>&1 || true

# Phase 1b: DCV installation

# GNOME session environment files
cat > /home/ubuntu/.gnomerc << 'SCRIPT_EOF'
export XDG_CURRENT_DESKTOP=ubuntu:GNOME
export GNOME_SHELL_SESSION_MODE=ubuntu
export XDG_DATA_DIRS=/usr/share/gnome:/usr/local/share:/usr/share:/var/lib/snapd/desktop
SCRIPT_EOF
chown ubuntu:ubuntu /home/ubuntu/.gnomerc
chmod 644 /home/ubuntu/.gnomerc

cat > /etc/skel/.gnomerc << 'SCRIPT_EOF'
export XDG_CURRENT_DESKTOP=ubuntu:GNOME
export GNOME_SHELL_SESSION_MODE=ubuntu
export XDG_DATA_DIRS=/usr/share/gnome:/usr/local/share:/usr/share:/var/lib/snapd/desktop
SCRIPT_EOF
chmod 644 /etc/skel/.gnomerc

mkdir -p /home/ubuntu/.config /etc/skel/.config
echo "yes" > /home/ubuntu/.config/gnome-initial-setup-done
chown -R ubuntu:ubuntu /home/ubuntu/.config
echo "yes" > /etc/skel/.config/gnome-initial-setup-done

# install-dcv.sh (LISTEN_PORT baked in; runtime vars escaped with \$)
cat > /root/install-dcv.sh << SCRIPT_EOF
#!/bin/bash
set -x
mkdir -p /tmp/cfn
cd /tmp/cfn
export DEBIAN_FRONTEND=noninteractive

# Fix any interrupted dpkg from previous phase
dpkg --configure -a

timedatectl set-timezone Asia/Karachi

if sudo -H -u ubuntu bash -c 'cd ~ && wget -q -O brave.sh https://raw.githubusercontent.com/mmg10/cfg/main/brave.sh && bash brave.sh && rm brave.sh'; then
    echo "[PASS] brave.sh"
else
    echo "[FAIL] brave.sh"
fi


# DCV prerequisites
apt-get install -q -y ubuntu-desktop-minimal gdm3 dpkg-dev pulseaudio-utils

# DCV server
OS_VERSION=$(. /etc/os-release; echo $VERSION_ID | sed -e 's/\.//g')
wget https://cdn.ni-sp.com/dcv-ubuntu2604-x86_64.2026.0.tgz

tar -xvzf dcv-ubuntu2604-x86_64.2026.0.tgz && cd nice-dcv-*-ubuntu2604-x86_64
apt-get install -y --allow-downgrades ./nice-dcv-server_*.deb ./nice-dcv-web-viewer_*.deb ./nice-dcv-gnome-shell-extension_*.deb
usermod -aG video dcv

# QUIC UDP transport
cp /etc/dcv/dcv.conf /etc/dcv/dcv.conf."\$(date +"%Y-%m-%d")"
sed -i "s/^#enable-quic-frontend=true/enable-quic-frontend=true/g" /etc/dcv/dcv.conf

# Listen port
sed -i "/^web-port=/d" /etc/dcv/dcv.conf
sed -i "/^quic-port=/d" /etc/dcv/dcv.conf
sed -i "/^\[connectivity\]/a web-port=${LISTEN_PORT}" /etc/dcv/dcv.conf
sed -i "/^\[connectivity\]/a quic-port=${LISTEN_PORT}" /etc/dcv/dcv.conf

# Higher web client max resolution
sed -i "/^\[display/a web-client-max-head-resolution=(1920, 1080)" /etc/dcv/dcv.conf

# Target FPS
sed -i 's/^#*target-fps *=.*/target-fps=30/' /etc/dcv/dcv.conf

systemctl daemon-reload
chown -R ubuntu:ubuntu /home/ubuntu/.config

rm -f \$0
SCRIPT_EOF
chmod 740 /root/install-dcv.sh
/root/install-dcv.sh > /var/log/install-dcv.log 2>&1 || true

# Finalize: schedule post-reboot tasks and reboot
systemctl set-default multi-user.target
systemctl daemon-reload
systemctl enable dcv-post-reboot


echo "User data script completed at $(date)"

sleep 1 && reboot
