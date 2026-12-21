#!/bin/bash
# Stub both tools so even the seeded branch has no simulator or account access.
set -euo pipefail
cd "$(dirname "$0")"
a=AAAAAAAA-1111-1111-1111-111111111111
b=BBBBBBBB-2222-2222-2222-222222222222
xcrun() { echo "probe $*"; }
maestro() { echo "driver $*"; }
run_pair() ( source ./two-user.sh "$@" ; )
for bad in "$a" "$(echo "$a" | tr A-Z a-z)" "booted" ""; do
    if out=$(run_pair --seeded "$a" "$bad"); then exit 1; else [[ $? == 2 && -z "$out" ]]; fi
done
dry=$(run_pair --dry-run "$a" "$b")
[[ "$dry" == $'Checking seeded Tasks for Aspen\nChecking seeded Tasks for Juniper' ]]
actual=$(run_pair --seeded "$a" "$b")
expected=$(cat <<END
Checking seeded Tasks for Aspen
driver --device $a test -e OWN=Aspen -e FOREIGN=Juniper two-user.yaml
Checking seeded Tasks for Juniper
driver --device $b test -e OWN=Juniper -e FOREIGN=Aspen two-user.yaml
END
)
[[ "$actual" == "$expected" ]]
