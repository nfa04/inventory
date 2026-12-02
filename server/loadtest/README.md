<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# Load tests

A standalone crate (not part of the server crate) that drives the real HTTP API.
It uses a separate Postgres database `inventory_load`, never the dev database.

## Prerequisites
- the Postgres container `inv-pg-test` (`postgres://inventory:dev@localhost:55432`), driven through `podman exec`
- `cargo build --release` in `server/` and in `server/loadtest/`

## Run
```sh
cd server/loadtest
cargo build --release
./setup.sh $PWD/../target/release/home-inventory-server   # recreate DB, start server on :18080, seed (~1 min)
./runall.sh                                                # login burst, cold pull, lookup, steady (60 s), SQL verify
SECS=20 ./runall.sh                                        # shorter steady phase
./exp.sh <server-binary> [ENV=val ...]                     # restart server with env overrides, rerun the scenarios
./stop.sh
```
`setup.sh` creates 5 households x 3 users (`h<N>u<M>`, password `loadpass-123`). Household 0 gets
200 locations, 3,000 products, 10,000 items and 50,000 adjustments, pushed through the real API in
batches of 200 ops; the others are small. Server stdout goes to `state/server.log`.

## Subcommands of `inventory-loadtest`
Common options: `--base URL` (default `http://127.0.0.1:18080`), `--pid N` (server pid; samples
`VmRSS`/`VmHWM` from `/proc` every 200 ms and prints start/peak/end).

| command | what it does |
|---|---|
| `seed` | pushes a household's data; writes the id lists to `--state` |
| `mkusers` | creates `h0u1`, `h0u2` through the admin API |
| `steady --devices 20 --secs 60` | each device: push 1-20 mixed ops, then pull since its rev. Afterwards: converge 4 tracked devices and compare their incrementally pulled rows (id, rev, content hash) with a fresh full pull |
| `coldpull --rounds N` | new device pulls everything at limit 500 and 1000 (`--gzip 1` to accept gzip) |
| `login --n 20 --rounds 3` | concurrent logins, plus a 10 ms `/healthz` probe to show async-runtime stalls |
| `lookup --secs 10 --conc 20` | product lookup, household hits only (`OFF_ENABLED=false`; no external traffic) |

`verify.sh` checks in SQL that every `items.quantity` equals the sum of its adjustments and that no
`rev` is duplicated within a household.
`postgres-lowmem.conf` holds recommended Postgres settings for small hosts.
