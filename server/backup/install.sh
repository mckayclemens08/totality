#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")"
base=/home/ubuntu/totality/backups
for dir in "$base" "$base"/{nights,matrix,status}; do
    [[ ! -L $dir ]] || exit 1
done
install -d -o root -g root -m 0711 "$base"
install -d -o root -g root -m 0700 "$base/nights"
install -d -o 1000 -g 1000 -m 0700 "$base/matrix"
install -d -o root -g root -m 0755 "$base/status"
install -m 0755 backup.sh /usr/local/sbin/totality-backup
install -m 0644 totality-backup.{service,timer} /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now totality-backup.timer
