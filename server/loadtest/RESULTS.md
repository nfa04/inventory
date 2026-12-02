<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# Load test results

Host: 16 cores, shared with other jobs (load average 7-16 during runs, so absolute numbers are noisy).
Server: release build, 2 tokio workers, pool of 5, Postgres 17 in Podman, `OFF_ENABLED=false`.
Data: household 0 with 200 locations, 3,000 products, 10,000 items, 50,000 adjustments (63,200 ops
seeded through the push API in batches of 200) plus 4 small households, 15 users.
"Before" = the server as committed. "After" = this work. All scenarios in `runall.sh`.

## Summary

| metric | before | after | note |
|---|---|---|---|
| server RSS idle | 32 MiB (after bootstrap hash) | 12 MiB | idle is mainly the bootstrap Argon2 hash and glibc, not a code path |
| RSS peak, 20-login burst | 507 MiB | 36 MiB | semaphore of 2 concurrent hashes |
| RSS 3 s after the burst | 519 MiB (stayed ~190 MiB for the rest of the run) | 12.5 MiB | `mallopt` mmap threshold |
| RSS during cold pull / steady / lookup | 507 (carried over) / 186 / 166 MiB | 13 / 13 / 13 MiB | same carry-over effect |
| VmHWM whole run | 518 MiB | 36 MiB | |
| login burst (20 concurrent x3) | 33 req/s, p50 78 ms, p99 109 ms | 19-24 req/s, p50 150-270 ms, p99 330-650 ms | slower on purpose: 2 hashes at a time |
| /healthz probe during burst | p99 2.3 ms | p99 0.5-6 ms | the runtime was not blocked before or after |
| cold pull, 63,200 rows | limit 500: 0.69 s, limit 1000: 0.46 s | 0.60 s / 0.45 s | unchanged, 57 MB of JSON |
| steady, 20 devices, push+pull | 497 ops/s (run 1), 713 ops/s (A/B runs) | 399-616 ops/s (noisy run 1), 940-954 ops/s (A/B runs) | A/B: about +32% |
| steady pull latency p50 / p99 (A/B) | 98 ms / 199 ms | 3.2 ms / 4.3 ms | pull no longer waits for a pool connection |
| steady push latency p50 / p99 (A/B) | 158 / 274 ms | 190 / 250-280 ms | 20 devices queue on one household lock; p50 not improved, throughput is |
| lookup, 20 conc (quiet host) | 7056 req/s, p50 2.7 ms | 7202 req/s, p50 2.7 ms | unchanged |
| seed 63,200 ops | 52.5 s | 37.3 s | |
| Postgres container memory | 165-178 MB | 133-168 MB | default config in both; difference is noise/restart, not an optimization |

The first full "after" run (`state/final.log`) ran while the host load average was 14 and gave only
399 ops/s with a push p99 of 1.4 s; the interleaved A/B (`ab.sh`, same DB, same minute, 2 rounds
each) is the fairer comparison and is what the "A/B" figures are. Treat the exact percentages as
indicative.

## Correctness under load
Run after every steady phase, before and after the changes:
- SQL: `items` whose quantity differs from the sum of their adjustments: **0** (baseline: 14,312
  items / 72,456 adjustments; final: 12,903 / 63,043 after the fresh seed run). No duplicate `rev` within a household.
- Pull convergence: 4 devices that pulled continuously (page size 500, while 20 devices wrote) ended
  with exactly the same row set, revs and contents as a fresh full pull (80-100k rows each):
  missing=0, extra=0, differing=0. Every page was also checked for `since < rev <= next_since`.
- Push rejections under load: 0; request errors: 0 in every scenario.

## Optimizations kept
1. **Argon2 limited to 2 concurrent hashes (`auth.rs`).** It already ran in `spawn_blocking`, but 20 parallel
   logins each allocated 19 MiB. Peak RSS 507 -> ~50 MiB (with the allocator tweak below, 36 MiB in the final run). Cost: a burst of 20
   logins takes longer (p99 ~110 -> ~330 ms). Irrelevant for a household; the runtime stays responsive.
2. **`mallopt(M_MMAP_THRESHOLD=256K, M_TRIM_THRESHOLD=1M)` at startup (`main.rs`, glibc Linux only).** glibc grows
   its mmap threshold dynamically, so after the first freed 19 MiB buffer the next ones came from the heap
   and were never returned. With the fix RSS goes back to 12 MiB after a burst (before: stayed at 60-500 MiB).
   Equivalent without code: `MALLOC_MMAP_THRESHOLD_=262144 MALLOC_TRIM_THRESHOLD_=1048576`.
3. **`max_blocking_threads(4)`.** Bounds thread stacks and per-thread arenas. Effect not separately measurable.
4. **Per-household in-process gate before taking a pool connection (`sync.rs`).** Previously up to 5 pushes
   waited for the advisory lock while *holding* all 5 pool connections, starving pulls and auth. Now pulls
   p50 98 ms -> 3 ms. The advisory lock stays as the authoritative lock, so contract ordering is unchanged.
5. **Fewer round trips in push.** `nextval('change_seq')` inlined into the write statements; the adjustment
   is one CTE statement (lock item, insert idempotently with `ON CONFLICT DO NOTHING`, bump item) instead of
   6 statements; item upsert's location check is folded into the product lookup; savepoints are only used
   for location/product upserts, the only ops that can fail after they begin writing (all other ops
   validate before their first write, and a failed one is still reported per-op). About +32% push throughput.
6. **Push body limit 4 MiB** explicitly (`lib.rs`). axum's default was 2 MiB; 1000 ops is far below both.
7. **New password hashes use Argon2id m=12 MiB, t=3, p=1** (OWASP-listed), 19 -> 12 MiB per hash. Existing hashes
   verify with their own embedded parameters. Not visible in the burst test, which verifies existing 19 MiB hashes.
8. **Contract change requested by the coordinator:** an adjustment only bumps the item's `rev`; it no longer sets
   `items.updated_at = now()`. New test `adjustment_does_not_move_item_updated_at`.

## Rejected / not needed
- **mimalloc**: login burst RSS 63-83 MiB vs 68 MiB for glibc, idle 18 vs 10 MiB. No gain, extra C dependency.
- **`MALLOC_ARENA_MAX=2`**: no benefit (peaks 68-124 MiB, noisier). The real problem was the mmap threshold.
- **New `(household_id, rev)` indexes / migration 0002**: they already exist in 0001 for all four tables.
  `EXPLAIN ANALYZE` of the pull query: index scan on `*_rev_idx`, 501 rows in 0.2 ms, 19 buffers. Barcode lookup:
  index scan, 0.05 ms. No migration was added. Not added either: an index on `item_adjustments(item_id)`
  (nothing in the server queries by it; only my verification SQL does).
- **Pool size change**: 5 is enough once pushes no longer hold connections while waiting; not changed.
- **Compression / JSON overhead**: pull of 63k rows is 0.45-0.7 s and RSS-neutral, so no change. The existing gzip layer only
  acts when a client sends `Accept-Encoding`.
- **Pull restructuring** (fetch only revs first, avoid decoding up to 4x `limit` rows): cold pull is already < 1 s for 63k rows.
- **Release-profile changes (LTO etc.)**: they affect binary size, not the RSS this task targets.

## PostgreSQL
Default config: container 158-178 MB at idle/after load (shared_buffers 128 MB, 5 backends of ~21 MB RSS each, mostly shared pages).
`postgres-lowmem.conf` (shared_buffers 32 MB, max_connections 20, work_mem 2 MB, smaller WAL, jit off) was checked to parse and start in a
throwaway second instance inside the container (since removed). I could not run the server against it, so
**its memory saving is not measured**; the numbers there are recommendations. A pgbench run of hot-path statements against it
vs the default instance was not a fair comparison (fresh restore vs bloated tables) and is not reported.
Observation: `items` is updated on every adjustment and `rev` is indexed, so those updates are never HOT; keep autovacuum on.

## Remaining risks
- Savepoint removal relies on item/adjustment/delete ops being unable to fail after writing; a surprise DB error
  there aborts the whole push (HTTP 500, nothing applied) instead of a per-op rejection. Unique violations are impossible for
  these ops (checked or `ON CONFLICT`).
- The in-process gate assumes nothing; with several server processes the advisory lock still serializes correctly.
- The mallopt tweak is glibc-only; musl builds need a different strategy (musl malloc is already conservative).
- Measurements were taken on a busy shared host; absolute figures vary +-30%.
- `cargo fmt` and clippy are not installed locally, so formatting and lints were not checked here.
