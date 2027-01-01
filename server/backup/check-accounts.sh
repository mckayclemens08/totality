#!/bin/bash
# Run on the Mac that holds the key. Opens a night's sealed copy of the account database and restores it
# into a throwaway Postgres on the server, in memory and with no network. The opened copy never touches a disk.
# Prints how many rows came back in each table. It passes only when LIVE_COUNTS names a file made by running
# counts.sql on the live database, and every table there came back with every row.
set -euo pipefail
umask 077
key=${BACKUP_KEY:-$HOME/.totality-backup/key.pem}
server=(ssh -i "$HOME/.ssh/totality_server" "${TOTALITY_SERVER:?Set TOTALITY_SERVER to user@address}")
postgres=postgres@sha256:84962f84a57fd2e6333de040999ad81cb6497e10bbf428579955fec06c5db325
box=accounts-check-$$
trap '"${server[@]}" "docker rm -f $box" >/dev/null 2>&1 || true' EXIT
"${server[@]}" "docker run -d --name $box --network none --memory 1g --tmpfs /var/lib/postgresql/data:size=700m --tmpfs /tmp -e POSTGRES_HOST_AUTH_METHOD=trust $postgres >/dev/null
for i in \$(seq 30); do sleep 2; docker exec $box pg_isready -q -U postgres -h 127.0.0.1 && exit 0; done; exit 1"
# Supabase's own roles and add-ons don't exist in a plain Postgres, so pg_restore always reports some errors.
# shellcheck disable=SC2016
"${server[@]}" 'sudo sh -c "cat \$(ls /home/ubuntu/totality/backups/nights/????-??-??/accounts.cms | tail -1)"' |
    openssl cms -decrypt -binary -inform DER -inkey "$key" |
    "${server[@]}" "docker exec -i $box pg_restore -U postgres -d postgres --no-owner --no-acl >/dev/null 2>&1 || true"
restored=$("${server[@]}" "docker exec -i $box psql -U postgres -At" <"$(dirname "$0")/counts.sql")
printf '%s\n' "$restored"
if [[ ! -s ${LIVE_COUNTS:-} ]]; then
    echo "FAIL: not compared. Set LIVE_COUNTS to the live database's counts.sql output."
    exit 1
fi
awk 'NR == FNR { if (NF) back[$1] = $2; next }
    NF { total++; if (!($1 in back)) tables++; else if (back[$1] != $2) rows++ }
    END {
        if (total && !tables && !rows) { print "PASS: " total " tables"; exit 0 }
        print "FAIL: " total + 0 " tables, " tables + 0 " missing, " rows + 0 " with a different row count"; exit 1
    }' <(printf '%s\n' "$restored") "$LIVE_COUNTS"
