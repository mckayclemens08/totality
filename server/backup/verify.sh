#!/bin/bash
set -euo pipefail
umask 077
export LC_ALL=C
root=${TOTALITY_ROOT:-/home/ubuntu/totality}
base=${BACKUP_ROOT:-$root/backups}
tmp=
cid=

cleanup() {
    local rc=$?
    trap - EXIT
    if [[ -n $cid ]]; then docker rm -f "$cid" || rc=1; fi
    if [[ -n $tmp ]]; then rm -rf -- "$tmp" || rc=1; fi
    if (( rc )); then echo FAIL >&3; else echo PASS >&3; fi
    exit "$rc"
}
exec 3>&1 >/dev/null 2>&1
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
exec 9>"$base/backup.lock"
flock -n 9

night=
for entry in "$base"/nights/*; do
    [[ -d $entry && ! -L $entry && ${entry##*/} =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || continue
    night=$entry
done
[[ -n $night && -d $base/matrix && ! -L $base/matrix ]]
number=$(cat "$night/matrix-number")
[[ $number =~ ^[1-9][0-9]*$ ]]
tmp=$(mktemp -d "$base/.verify.XXXXXXXX")
cp -a "$base/matrix" "$tmp/matrix"
install -m 0444 "$night/tuwunel.toml" "$tmp/tuwunel.toml"
install -d -m 0700 -o 1000 -g 1000 "$tmp/data"
# Restore selects the latest ID. Refuse to test a newer, unpaired database.
[[ -f $tmp/matrix/meta/$number ]]
for file in "$tmp"/matrix/meta/*; do
    id=${file##*/}
    [[ $id =~ ^[1-9][0-9]*$ ]] || continue
    (( id <= number )) || exit 1
done

image=$(awk '$1 == "tuwunel:" {found=1} found && $1 == "image:" {print $2; exit}' "$root/compose.yml")
[[ $image =~ ^ghcr.io/matrix-construct/tuwunel@sha256:[a-f0-9]{64}$ ]]
cid=$(docker create --pull=never --network none --user 1000:1000 --cap-drop ALL \
    --security-opt no-new-privileges --read-only --tmpfs /tmp -i \
    -e TUWUNEL_CONFIG=/etc/tuwunel.toml -e TUWUNEL_LOG=info \
    -v "$tmp/tuwunel.toml:/etc/tuwunel.toml:ro" -v "$tmp/matrix:/backups" \
    -v "$tmp/data:/var/lib/tuwunel" "$image" --restore-backup --maintenance)
docker start "$cid"
deadline=$((SECONDS + 600))
while true; do
    docker logs "$cid" >"$tmp/log" 2>&1
    if grep -Eiq 'error|panic|fatal|corruption|failed to restore' "$tmp/log"; then exit 1; fi
    state=$(docker inspect -f '{{.State.Status}}:{{.State.ExitCode}}' "$cid")
    [[ $state == running:0 || $state == exited:0 ]]
    # A fresh empty database can open successfully too. Require restored tables.
    if [[ -s $tmp/data/CURRENT ]] && compgen -G "$tmp/data/*.sst" &&
        grep -Eiq 'restored|restor(e|ation).*complet|successfully restor' "$tmp/log" &&
        grep -Eiq 'opened.*(database|rocksdb)|(database|rocksdb).*opened|database is ready' "$tmp/log"; then
        break
    fi
    [[ $state == running:0 ]] && (( SECONDS < deadline )) || exit 1
    sleep 2
done

count() {
    find "$1" -type f -printf . | wc -c
}
saved=$(count "$night/data/media")
live=$(count "$root/data/media")
[[ $saved == "$live" ]]
