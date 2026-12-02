#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Quick experiment: exp.sh <binary> [ENV=val ...]  -> restarts server and runs login, coldpull, steady (SECS) and prints key lines.
cd "$(dirname "$0")"; BIN=$1; shift
./stop.sh; ./start.sh "$BIN" "$@" || exit 1; sleep 1
SECS=${SECS:-30} ./runall.sh 2>&1 | grep -E '^(RSS|PG|==|steady|push|pull |login |lookup |cold|healthz|PULL|items|device 0|initial)' 
