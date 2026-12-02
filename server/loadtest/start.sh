#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Usage: start.sh <server-binary> [VAR=value ...]  (server env overrides, e.g. MALLOC_ARENA_MAX=2)
cd "$(dirname "$0")"; mkdir -p state
BIN=$1; shift
env DATABASE_URL=postgres://inventory:dev@localhost:55432/inventory_load BIND=127.0.0.1:18080 OFF_ENABLED=false \
  ADMIN_BOOTSTRAP_USER=h0u0 ADMIN_BOOTSTRAP_PASSWORD=loadpass-123 RUST_LOG=warn WEB_DIR=/nonexistent "$@" \
  setsid "$BIN" > state/server.log 2>&1 < /dev/null &
echo $! > state/server.pid
for i in $(seq 50); do curl -sf http://127.0.0.1:18080/healthz >/dev/null && exit 0; sleep 0.2; done
echo "server did not start"; cat state/server.log; exit 1
