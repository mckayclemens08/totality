#!/bin/bash
# After a restore: is every file the night recorded back, and the same? Prints PASS or FAIL and how many
# were missing or changed, never a name. Usage: check-restore.sh NIGHT RESTORED
set -uo pipefail
export LC_ALL=C
night=${1:?night folder}
restored=${2:?restored folder}
total=0 missing=0 changed=0
if [[ -s $night/manifest ]]; then
    while IFS=$'\t' read -r size path; do
        # The account copy is restored into Postgres and checked by check-accounts.sh.
        case ${path#./} in accounts.cms|matrix-number) continue ;; esac
        total=$((total + 1))
        if [[ ! -f $night/$path || ! -f $restored/$path ]]; then
            missing=$((missing + 1))
        elif (( $(wc -c <"$night/$path") != size )) || ! cmp -s "$night/$path" "$restored/$path"; then
            changed=$((changed + 1))
        fi
    done <"$night/manifest"
fi
if (( total && !missing && !changed )); then
    echo "PASS: $total files"
else
    echo "FAIL: $total files, $missing missing, $changed changed"
    exit 1
fi
