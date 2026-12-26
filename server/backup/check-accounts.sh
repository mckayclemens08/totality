#!/bin/bash
# Run on the Mac that holds the key. Opens a night's sealed copy of the account database and restores it
# into a throwaway Postgres on the server, in memory and with no network. The opened copy never touches a disk.
# Prints how many rows came back in each schema, to compare with the live database.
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
"${server[@]}" "docker exec -i $box psql -U postgres -At" <<'SQL'
select n.nspname || ': ' || sum((xpath('/row/c/text()', query_to_xml(format('select count(*) as c from %I.%I', n.nspname, c.relname), false, true, '')))[1]::text::bigint) || ' rows in ' || count(*) || ' tables'
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where c.relkind = 'r' and n.nspname in ('public', 'private', 'auth', 'storage')
group by n.nspname order by n.nspname;
SQL
