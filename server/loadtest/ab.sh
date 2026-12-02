#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Interleaved A/B of steady + lookup on the same DB: ab.sh <binA> <binB> [rounds]
cd "$(dirname "$0")"
for r in $(seq ${3:-2}); do for bin in "$1" "$2"; do
  ./stop.sh; ./start.sh "$bin" || exit 1; sleep 1; B="--base http://127.0.0.1:18080 --pid $(cat state/server.pid)"
  echo "## $(basename $bin) round $r  load: $(cut -d' ' -f1 /proc/loadavg)"
  ./target/release/inventory-loadtest lookup $B --secs 8 | grep -E "^lookup  "
  ./target/release/inventory-loadtest steady $B --secs 25 | grep -E "steady:|^push|^pull  "
done; done
