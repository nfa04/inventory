#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Runs every scenario against an already-seeded, running server (start.sh). Usage: runall.sh [label]
cd "$(dirname "$0")"
LT=./target/release/inventory-loadtest; PID=$(cat state/server.pid); B="--base http://127.0.0.1:18080 --pid $PID"
pgmem() { echo "PG[$1] $(podman stats --no-stream --format '{{.MemUsage}}' inv-pg-test)"; }
echo "== idle"; sleep 2; grep -E 'VmRSS|VmHWM|Threads' /proc/$PID/status | tr '\n' ' '; echo; pgmem idle
echo "== login burst"; $LT login $B; pgmem after-login; sleep 3; echo "RSS 3s after login: $(grep VmRSS /proc/$PID/status)"
echo "== cold pull"; $LT coldpull $B --rounds 2; pgmem after-coldpull
echo "== lookup"; $LT lookup $B --secs 10
echo "== steady"; $LT steady $B --secs ${SECS:-60}; pgmem after-steady
echo "== verify"; ./verify.sh
sleep 5; echo "RSS 5s after all: $(grep -E 'VmRSS|VmHWM' /proc/$PID/status | tr '\n' ' ')"; pgmem final
