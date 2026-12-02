#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
cd "$(dirname "$0")"
[ -f state/server.pid ] && kill "$(cat state/server.pid)" 2>/dev/null; rm -f state/server.pid; sleep 0.5; exit 0
