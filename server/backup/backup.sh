#!/bin/bash
set -euo pipefail
umask 077
export LC_ALL=C
root=${TOTALITY_ROOT:-/home/ubuntu/totality}
base=${BACKUP_ROOT:-$root/backups}
nights=$base/nights
status=$base/status
secrets=${BACKUP_SECRETS:-/etc/totality-backup}
# Postgres 17, the same as Supabase runs, pinned by digest.
postgres=postgres@sha256:84962f84a57fd2e6333de040999ad81cb6497e10bbf428579955fec06c5db325
why="Backup setup failed"
night=
partial=

# Never put command diagnostics (which can include private filenames) in the journal.
exec >/dev/null 2>&1
finish() {
    local rc=$? tmp at
    trap - EXIT
    # Nothing half made stays behind, and a night that was being replaced comes back.
    if [[ -n $night ]]; then
        rm -rf -- "$partial"
        if [[ ! -d $night && -d $night.previous ]]; then mv "$night.previous" "$night"; fi
    fi
    docker rm -f totality-accounts-dump || true
    at=$(date -u +%FT%TZ)
    tmp=$(mktemp "$status/.status.XXXXXXXX")
    if (( rc )); then
        printf '{"ok":false,"at":"%s","why":"%s"}\n' "$at" "$why" >"$tmp"
    else
        printf '{"ok":true,"at":"%s","matrix":%s,"files":%s,"bytes":%s}\n' \
            "$at" "$matrix" "$files" "$bytes" >"$tmp"
    fi
    chmod 0644 "$tmp"
    mv -f "$tmp" "$status/status.json"
    exit "$rc"
}
[[ -d $base && ! -L $base && -d $nights && ! -L $nights ]]
exec 9>"$base/backup.lock"
# A run that finds another one (or the restore check) going leaves the status alone.
flock -n 9
trap finish EXIT
trap 'exit 1' HUP INT TERM

why="Too little space"
free=$(df -Pk "$base" | awk 'END {print $4}')
[[ $free =~ ^[0-9]+$ ]] && (( free >= 6 * 1024 * 1024 )) || exit 1

latest() {
    local path number max=0
    for path in "$base"/matrix/meta/*; do
        number=${path##*/}
        [[ -f $path && ! -L $path && $number =~ ^[1-9][0-9]*$ ]] || continue
        if (( number > max )); then max=$number; fi
    done
    echo "$max"
}

before=$(latest)
why="Matrix signal failed"
docker kill --signal=USR2 totality-tuwunel-1
why="Matrix backup timed out"
deadline=$((SECONDS + ${BACKUP_TIMEOUT:-600}))
while true; do
    matrix=$(latest)
    if (( matrix > before )); then break; fi
    (( SECONDS < deadline )) || exit 1
    sleep 1
done

why="Snapshot copy failed"
day=$(date -u +%F)
[[ ! -L $nights/$day && ! -L $nights/$day.partial ]]
night=$nights/$day
partial=$night.partial
rm -rf -- "$partial"
mkdir -p "$partial/data"
copy() {
    local dest=$partial/$2
    # Start the retry clean so a vanished file cannot leave a truncated copy.
    if ! cp "$1" "$root/$2" "$dest"; then
        rm -rf -- "$dest"
        cp "$1" "$root/$2" "$dest"
    fi
}
for item in data/media blobs-data mailboxes social-media-data; do
    copy -al "$item"
done
for item in profiles push-data matrix-guard-data .env secrets cloudflared compose.yml tuwunel.toml cloudflared.yml; do
    copy -a "$item"
done
echo "$matrix" >"$partial/matrix-number"

# The account database, read with a login that can't write, and sealed before it touches the disk.
# Only the owner's Mac holds the key that opens it. If this fails the night is still kept, then reported.
accounts=1
dump() {
    set -a
    # shellcheck disable=SC1091
    . "$secrets/db.env" || return 1
    set +a
    timeout 900 docker run --rm --name totality-accounts-dump --pull=never --read-only --cap-drop ALL --security-opt no-new-privileges --memory 256m \
        -e PGHOST -e PGPORT -e PGUSER -e PGDATABASE -e PGPASSWORD -e PGSSLMODE=verify-full -e PGSSLROOTCERT=/ca.pem \
        -v "$secrets/supabase-ca.pem:/ca.pem:ro" "$postgres" pg_dump -Fc --no-owner |
        openssl cms -encrypt -binary -stream -aes-256-cbc -outform DER -out "$partial/accounts.cms" "$secrets/public.pem"
}
if ! (dump) || [[ ! -s $partial/accounts.cms ]]; then
    accounts=0
    rm -f -- "$partial/accounts.cms"
fi

why="Snapshot count failed"
sizes() {
    if [[ $OSTYPE == darwin* ]]; then
        find "$partial" -type f -exec stat -f %z {} +
    else
        find "$partial" -type f -printf '%s\n'
    fi
}
totals=$(sizes | awk '{bytes += $1} END {printf "%d %.0f\n", NR, bytes}')
read -r files bytes <<<"$totals"

# What this night holds, so a restore can be held against it.
if [[ $OSTYPE == darwin* ]]; then
    (cd "$partial" && find . -type f -exec stat -f '%z%t%N' {} +) >"$night.partial.list"
else
    (cd "$partial" && find . -type f -printf '%s\t%P\n') >"$night.partial.list"
fi
mv "$night.partial.list" "$partial/manifest"

why="Snapshot publication failed"
old=$night.previous
if [[ -d $night ]]; then
    rm -rf -- "$old"
    mv "$night" "$old"
fi
if ! mv "$partial" "$night"; then
    if [[ -d $old ]]; then mv "$old" "$night"; fi
    exit 1
fi
rm -rf -- "$old"

why="Snapshot rotation failed"
dates=()
for entry in "$nights"/*; do
    # Left by a night the machine went off in the middle of.
    if [[ -d $entry && ! -L $entry && ${entry##*/} =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\.(partial|previous)$ ]]; then
        rm -rf -- "$entry"
        continue
    fi
    [[ -d $entry && ! -L $entry && ${entry##*/} =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || continue
    dates+=("$entry")
done
for ((i=0; i<${#dates[@]}-7; i++)); do
    rm -rf -- "${dates[i]}"
done

why="Account database copy failed"
(( accounts ))
