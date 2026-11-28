#!/usr/bin/env bash
# Install the nightly auto-update timer on this host (the Pi or the VPS).
# Usage: ./scripts/install-auto-update.sh [HH:MM]   (default 04:00)
set -euo pipefail

[ "$(id -u)" -eq 0 ] || exec sudo "$0" "$@"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TIME="${1:-04:00}"

install -m 0755 "$SCRIPT_DIR/auto-update.sh" /usr/local/sbin/auto-update

cat > /etc/systemd/system/auto-update.service <<EOF
[Unit]
Description=Upgrade all packages and container images, reboot if needed
Wants=network-online.target
After=network-online.target docker.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/auto-update
TimeoutStartSec=2h
EOF

cat > /etc/systemd/system/auto-update.timer <<EOF
[Unit]
Description=Nightly auto-update

[Timer]
OnCalendar=*-*-* $TIME
RandomizedDelaySec=15min
Persistent=true

[Install]
WantedBy=timers.target
EOF

cat > /etc/logrotate.d/auto-update <<EOF
/var/log/auto-update.log {
    monthly
    rotate 12
    compress
    missingok
    notifempty
}
EOF

systemctl daemon-reload
systemctl enable --now auto-update.timer
systemctl list-timers auto-update.timer --no-pager
