#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# End-to-end test: the real Flutter sync engine (two simulated devices) against
# a real server and Postgres.
#
#   scripts/e2e.sh
#
# Creates a fresh database, starts the server on a free port with OFF disabled,
# runs `flutter test --tags e2e` against it, then stops the server and drops
# the database.
#
# Environment (all optional):
#   E2E_PG_URL     superuser URL of a Postgres to use
#                  (default postgres://inventory:dev@localhost:55432/inventory,
#                  the dev container from the README; CI sets its own)
#   E2E_PSQL       command to run psql with (default: auto, `psql` if installed,
#                  else `podman exec -i inv-pg-test psql`)
#   FLUTTER        flutter binary (default: flutter, else ~/flutter/bin/flutter)
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pg_url="${E2E_PG_URL:-postgres://inventory:dev@localhost:55432/inventory}"
db_name="inventory_e2e"
admin_user="admin"
admin_password="e2e-admin-password"

flutter_bin="${FLUTTER:-}"
if [ -z "$flutter_bin" ]; then
  if command -v flutter >/dev/null 2>&1; then flutter_bin=flutter; else flutter_bin="$HOME/flutter/bin/flutter"; fi
fi

if [ -n "${E2E_PSQL:-}" ]; then
  psql_cmd=($E2E_PSQL)
elif command -v psql >/dev/null 2>&1; then
  psql_cmd=(psql -q -v ON_ERROR_STOP=1)
else
  psql_cmd=(podman exec -i inv-pg-test psql -q -v ON_ERROR_STOP=1 -U inventory -d inventory)
fi
# psql on the host takes the URL; the podman fallback is already connected.
run_psql() {
  if [ "${psql_cmd[0]}" = psql ]; then "${psql_cmd[@]}" "$pg_url" "$@"; else "${psql_cmd[@]}" "$@"; fi
}

server_pid=""
log="$(mktemp -t inventory-e2e-server.XXXXXX)"
cleanup() {
  local rc=$?
  if [ -n "$server_pid" ] && kill -0 "$server_pid" 2>/dev/null; then
    kill "$server_pid" 2>/dev/null || true
    wait "$server_pid" 2>/dev/null || true
  fi
  run_psql -c "DROP DATABASE IF EXISTS $db_name WITH (FORCE)" >/dev/null 2>&1 || true
  if [ "$rc" -ne 0 ]; then
    echo "--- server log ($log) ---" >&2
    tail -n 40 "$log" >&2 || true
  else
    rm -f "$log"
  fi
  exit "$rc"
}
trap cleanup EXIT

echo "==> creating database $db_name"
run_psql -c "DROP DATABASE IF EXISTS $db_name WITH (FORCE)" >/dev/null
run_psql -c "CREATE DATABASE $db_name" >/dev/null

# Same credentials/host as pg_url, other database name.
db_url="${pg_url%/*}/$db_name"

port="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
echo "==> building and starting the server on 127.0.0.1:$port"
(cd "$root/server" && cargo build --release --locked)
DATABASE_URL="$db_url" \
BIND="127.0.0.1:$port" \
OFF_ENABLED=false \
ADMIN_BOOTSTRAP_USER="$admin_user" \
ADMIN_BOOTSTRAP_PASSWORD="$admin_password" \
HOUSEHOLD_NAME="E2E" \
WEB_DIR="$root/server/target/no-web" \
RUST_LOG=warn \
  "$root/server/target/release/home-inventory-server" >"$log" 2>&1 &
server_pid=$!

for _ in $(seq 1 60); do
  if curl -fsS "http://127.0.0.1:$port/healthz" >/dev/null 2>&1; then break; fi
  if ! kill -0 "$server_pid" 2>/dev/null; then echo "server exited early" >&2; exit 1; fi
  sleep 0.5
done
curl -fsS "http://127.0.0.1:$port/healthz" >/dev/null || { echo "server did not become healthy" >&2; exit 1; }

echo "==> running flutter e2e tests"
cd "$root/app"
E2E_SERVER_URL="http://127.0.0.1:$port" \
E2E_ADMIN_USER="$admin_user" \
E2E_ADMIN_PASSWORD="$admin_password" \
  "$flutter_bin" test --tags e2e test/e2e
