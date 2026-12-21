#!/bin/bash
# Owner-prepared booted simulators only. Never clear app data or attempt sign-in.
set -euo pipefail
export MAESTRO_CLI_NO_ANALYTICS=1
if [[ $# != 3 || ( $1 != --dry-run && $1 != --seeded ) ]]; then
    echo 'Usage: two-user.sh --dry-run|--seeded FIRST_UDID SECOND_UDID' >&2
    exit 2
fi
pattern='^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$'
[[ $2 =~ $pattern && $3 =~ $pattern ]] || exit 2
[[ $(echo "$2" | tr A-F a-f) != $(echo "$3" | tr A-F a-f) ]] || exit 2
cd "$(dirname "${BASH_SOURCE[0]}")"
if [[ $1 == --seeded ]]; then
    command -v maestro >/dev/null
    for device in "$2" "$3"; do
        xcrun simctl get_app_container "$device" app.totality.ios app >/dev/null
    done
fi
run_case() {
    echo "Checking seeded Tasks for $2"
    if [[ $mode == --seeded ]]; then
        maestro --device "$1" test -e OWN="$2" -e FOREIGN="$3" two-user.yaml
    fi
}
mode=$1
run_case "$2" Aspen Juniper
run_case "$3" Juniper Aspen
