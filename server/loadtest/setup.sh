#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Usage: setup.sh <server-binary> [extra env assignments...]
# Recreates database inventory_load, starts the server on :18080 (pid in state/server.pid),
# creates 5 households x 3 users and seeds them through the push API.
set -euo pipefail
cd "$(dirname "$0")"
BIN=${1:?server binary}; shift || true
PSQL="podman exec -i inv-pg-test psql -U inventory -v ON_ERROR_STOP=1 -q"
mkdir -p state
./stop.sh || true
$PSQL -d inventory -c "DROP DATABASE IF EXISTS inventory_load WITH (FORCE)" -c "CREATE DATABASE inventory_load"
./start.sh "$BIN" "$@"
LT=./target/release/inventory-loadtest
$LT mkusers --base http://127.0.0.1:18080
$PSQL -d inventory_load <<'SQL'
INSERT INTO households (id, name) SELECT gen_random_uuid(), 'H'||g FROM generate_series(1,4) g;
INSERT INTO users (id, household_id, username, password_hash, role)
SELECT gen_random_uuid(), h.id, 'h'||substr(h.name,2)||'u'||u, (SELECT password_hash FROM users WHERE username='h0u0'),
       CASE WHEN u=0 THEN 'admin' ELSE 'member' END
FROM (SELECT id, name FROM households WHERE name LIKE 'H%') h, generate_series(0,2) u;
SQL
for h in 1 2 3 4; do
  $LT seed --base http://127.0.0.1:18080 --user h${h}u0 --hh $h --locs 20 --products 100 --items 300 --adjs 500 --state state/state$h.json
done
$LT seed --base http://127.0.0.1:18080 --user h0u0 --hh 0 --locs 200 --products 3000 --items 10000 --adjs 50000 --state state/state.json
