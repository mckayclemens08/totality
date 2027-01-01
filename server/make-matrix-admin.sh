#!/bin/bash
# Makes `totality-admin` on the chat server, which account deletion needs, and keeps its token in .env for the
# guard. No username can be that name. Run once on the server, in ~/totality. It restarts chat twice, prints
# neither the password nor the token, and can be run again if it stops partway.
set -euo pipefail

# What the chat server is started with, once, to make the administrator. CI uses the same lines.
settings() {
  echo "TUWUNEL_LOGIN_WITH_PASSWORD=true"
  echo "TUWUNEL_ADMIN_EXECUTE_ERRORS_IGNORE=true"
  echo "TUWUNEL_ADMIN_EXECUTE=[\"users create-user totality-admin $1\", \"users reset-password totality-admin $1\", \"users make-user-admin totality-admin\"]"
}
ready() { for _ in $(seq 1 60); do curl -fs "$1/_matrix/client/versions" > /dev/null && return 0; sleep 1; done; echo "The chat server didn't come back." >&2; return 1; }
# The password goes in on standard input, so it's never in the list of running programs. Chat refuses a
# sign-in with no address, which Cloudflare adds to everyone else's.
token() {
  printf '{"type":"m.login.password","identifier":{"type":"m.id.user","user":"totality-admin"},"password":"%s"}' "$2" \
    | curl -fsS "$1/_matrix/client/v3/login" -H 'Content-Type: application/json' -H 'CF-Connecting-IP: 127.0.0.1' --data-binary @- \
    | sed -n 's/.*"access_token" *: *"\([^"]*\)".*/\1/p'
}
if [ "${1:-}" = settings ]; then settings "$2"; exit; fi
if [ "${1:-}" = token ]; then token "$2" "$(cat "$3")"; exit; fi

cd "$(dirname "$0")"; umask 077; chat=http://127.0.0.1:8008
if grep -q '^MATRIX_ADMIN_TOKEN=..' .env; then echo "There's an administrator already."; exit 0; fi
work=$(mktemp -d)
finish() { docker compose up -d tuwunel > /dev/null 2>&1; rm -f "$work/once.env" "$work/once.yml"; rmdir "$work"; }
trap finish EXIT
password=$(openssl rand -hex 24)
settings "$password" > "$work/once.env"
printf 'services:\n  tuwunel:\n    env_file: ["%s/once.env"]\n' "$work" > "$work/once.yml"
docker compose -f compose.yml -f "$work/once.yml" up -d tuwunel
ready "$chat"
made=$(token "$chat" "$password")
[ -n "$made" ] || { echo "The administrator couldn't sign in." >&2; exit 1; }
[ -z "$(tail -c1 .env)" ] || echo >> .env
echo "MATRIX_ADMIN_TOKEN=$made" >> .env
docker compose up -d tuwunel
ready "$chat"
printf 'header = "Authorization: Bearer %s"\n' "$made" | curl -fsS -K - "$chat/_synapse/admin/v2/users/@totality-admin:usetotality.com" > /dev/null
if [ -n "$(token "$chat" "$password" 2> /dev/null || true)" ]; then echo "Signing in with a password is still on." >&2; exit 1; fi
echo "The administrator is made, and its token is in .env."
