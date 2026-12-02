# API & Sync Contract (source of truth)

Project license: AGPL-3.0-or-later. Every source file starts with an `SPDX-License-Identifier: AGPL-3.0-or-later` comment.

The server (`server/`, Rust) and the app (`app/`, Flutter) MUST both follow this document exactly.
Any change is made **here first**.

## Conventions
- JSON, `snake_case` keys. All ids are UUID strings. The **client generates ids** (UUIDv7 preferred, v4 accepted).
- Timestamps: RFC 3339 UTC with milliseconds, e.g. `"2026-12-02T10:15:30.123Z"`. Dates: `"YYYY-MM-DD"`.
- `quantity` and `delta` are JSON numbers (decimals allowed, e.g. `0.5` kg).
- Auth: `Authorization: Bearer <token>` on every `/api/*` route except `POST /api/auth/login` and `GET /healthz`.
- Errors: HTTP 4xx/5xx with body `{"error":{"code":"<snake_code>","message":"<human text>"}}`.
  Codes: `unauthorized`, `forbidden`, `not_found`, `validation`, `conflict`, `internal`.
- Everything is scoped to the caller's `household_id`. Rows from other households are invisible.

## Entities (wire format)

```jsonc
// Location: a tree. Root locations have parent_id = null.
{ "id": "…", "parent_id": "…|null", "name": "Shelf 2", "code": "INVLOC:7K3QX|null",
  "sort": 0, "updated_at": "…", "deleted_at": null, "rev": 123 }

// Product
{ "id": "…", "barcode": "4012345678901|null", "name": "Tomatoes, canned", "brand": "…|null",
  "image_url": "…|null", "default_unit": "pcs", "source": "off|manual",
  "merged_into": "…|null", "updated_at": "…", "deleted_at": null, "rev": 124 }

// Item: a stock of one product at one location (optionally with an expiry date)
{ "id": "…", "product_id": "…", "location_id": "…", "quantity": 3, "unit": "pcs",
  "expires_on": "2027-03-01|null", "note": "…|null", "added_by": "<user id>",
  "updated_at": "…", "deleted_at": null, "rev": 125 }

// Adjustment: an append-only quantity change (the ONLY way quantity changes)
{ "id": "…", "item_id": "…", "delta": -1, "user_id": "…", "at": "…", "rev": 126 }

// User (public view)
{ "id": "…", "username": "noel", "role": "admin|member", "disabled": false }
```

- `rev` is assigned by the server from the global Postgres sequence `change_seq` on **every** insert or update of a row. Clients never send `rev`. If a client sends it anyway, the server ignores it.
- `units`: free text. Clients offer `pcs`, `g`, `kg`, `ml`, `l`, `pack`.
- An item with `quantity <= 0` is "out of stock". The app hides it by default and does not delete it. `quantity` may be negative on the server (because deltas commute), and clients display `max(0, quantity)`.
- Location `code` is unique per household among non-deleted locations. Generated label codes have the format `INVLOC:` + 6 chars of Crockford base32 (`0-9A-HJKMNP-TV-Z`), generated **on the client**. Any other raw scanned string (an existing sticker barcode) is also a valid code.

## Auth & users
| Method | Path | Body → Response |
|---|---|---|
| POST | `/api/auth/login` | `{username,password}` → `200 {token, user:User, household_id}` / `401` |
| POST | `/api/auth/logout` | → `204` (revokes the current token) |
| GET | `/api/me` | → `{user:User, household_id}` |
| GET | `/api/users` | → `[User]` (any member) |
| POST | `/api/users` | admin: `{username,password,role}` → `201 User` (`409 conflict` if the name is taken) |
| PATCH | `/api/users/{id}` | admin, or self for `password` only: `{password?, role?, disabled?}` → `User` |

- Tokens: 32 random bytes, base64url. The server stores only the SHA-256. Tokens do not expire, but disabling a user revokes all of their sessions.
- Bootstrap: on startup, if the `users` table is empty and `ADMIN_BOOTSTRAP_USER` and `ADMIN_BOOTSTRAP_PASSWORD` are set, the server creates the household (`HOUSEHOLD_NAME`, default `"Home"`) and that admin.

## Product lookup
`GET /api/products/lookup/{barcode}` returns
`{ "found": true, "source": "household|off", "product": { "barcode","name","brand","image_url","default_unit" } }`
or `{ "found": false }`.

The lookup order is:
1. A non-deleted household product with that barcode.
2. The `off_cache` table (hits are valid forever; misses are valid for 7 days).
3. Open Food Facts `https://world.openfoodfacts.org/api/v2/product/{barcode}?fields=product_name,brands,image_front_small_url,quantity`, with `User-Agent: HomeInventory/0.1` and a 5 s timeout. The result is stored in `off_cache`.

- This endpoint **never creates** a product. Clients create products through sync.
- If OFF is unreachable, the response is `{found:false}` and nothing is cached.
- `OFF_ENABLED=false` skips steps 2–3.

## Sync

### Push: `POST /api/sync/push`
```jsonc
{ "ops": [
  { "op_id": "<outbox uuid>", "entity": "location|product|item", "kind": "upsert", "data": { /* entity fields, without rev */ } },
  { "op_id": "…", "entity": "location|product|item", "kind": "delete", "data": { "id": "…", "updated_at": "…" } },
  { "op_id": "…", "entity": "adjustment", "kind": "create", "data": { "id","item_id","delta","at" } }
]}
```
Response `200`:
```jsonc
{ "results": [ { "op_id": "…", "status": "ok|rejected|merged", "code": "…?", "message": "…?", "merged_into": "…?" } ] }
```

Server rules (all ops are applied **in order, in one transaction per request**):
1. **Write ordering.** Every write path (push and user/product changes) first takes `pg_advisory_xact_lock(<household lock key>)` and only then calls `nextval('change_seq')`. This makes `rev` order equal commit order within a household, so pull by `rev > since` never skips rows.
2. **upsert** (location/product/item) uses last-writer-wins by the client `updated_at`:
   - If no row has that id, insert it.
   - If a row exists and `incoming.updated_at >= stored.updated_at`, overwrite it, and set `deleted_at = null` only if the incoming value is null.
   - Otherwise ignore the change. The result is still `ok`, because the next pull corrects the client.
   - **Item `quantity` is ignored on upsert.** It is set to 0 on insert and changes only through adjustments.
   - `added_by` is set by the server to the caller on insert.
3. **delete** sets `deleted_at = now()` (tombstone) using the same LWW rule. Rows are never hard-deleted.
4. **adjustment create** is idempotent by `id`: if an adjustment with that id already exists, the result is `ok` with no effect. Otherwise:
   - Insert the adjustment (`user_id` = caller).
   - Apply `items.quantity += delta`.
   - Bump the item's `rev` only. **Do NOT touch `items.updated_at`.** `updated_at` is purely the client clock of the last field edit, so LWW compares client timestamps only and a server clock never makes a device's later edit lose.
   - If the item does not exist or is not in the household, the result is `rejected` with `code: "item_missing"`.
5. **Product barcode merge.** Suppose a product upsert inserts a new id whose barcode equals that of a non-deleted product with a different id. Then:
   - The new row is stored with `deleted_at = now()` and `merged_into = <existing id>`.
   - All items that reference the new id are re-pointed to the existing id.
   - The result is `merged` with `merged_into`.
   - Every later item upsert whose `product_id` is a merged product is remapped to `merged_into` (follow the chain).
6. **Validation failures** (unknown parent, cross-household reference, or a duplicate location `code`, reported as `code: "code_conflict"`) give `rejected` for that op only. A rejected op does not abort the rest of the request; use savepoints.
7. Results are returned in request order. Clients delete an acked outbox entry when its status is `ok` or `merged`. They keep `rejected` entries and surface them in a "sync issues" list, from which the user can discard them.

### Pull: `GET /api/sync/pull?since=<rev>&limit=<n, default 500, max 1000>`
```jsonc
{ "locations": [Location], "products": [Product], "items": [Item], "adjustments": [Adjustment],
  "users": [User],            // always the full list (small), regardless of since
  "next_since": 4711,         // max rev contained in this page (or `since` if the page is empty)
  "has_more": false }
```
- The server returns household rows from all four entity tables with `rev > since`, **ordered by rev across tables**, capped at `limit` in total. Tombstones are included.
- The client upserts every row (server wins, keyed by id), stores `next_since`, and repeats while `has_more` is true.
- A product with `merged_into != null` makes the client re-point local items to the target product.

### Client sync algorithm
1. Push the outbox, oldest first, in batches of ≤ 200, until it is empty or the network fails.
2. Then pull until `has_more` is false.

Sync runs on app start, when connectivity returns, every 60 s in the foreground, on manual refresh, and 2 s after the last local write (debounced). Only one sync runs at a time.

Local writes apply to the local DB immediately (optimistically), with the outbox entry added in the **same transaction**. For adjustments, the client also applies the delta to its local `items.quantity`. When pulled rows arrive, they overwrite local values. Pulled values already include every pushed adjustment, because push always runs before pull.

**Pending local edits win over pulled rows.** If a pulled row has an un-pushed outbox `upsert` or `delete` for the same id (one created during the sync), the client keeps its local field values and only updates `rev`. For items, the client sets `quantity = pulled.quantity + sum(un-pushed local adjustment deltas)`. The next push resolves the row via LWW.

## Health & about
`GET /healthz` returns `200 "ok"` (no auth).

`GET /api/about` (no auth) returns `{ "name":"home-inventory", "version":"<crate version>", "license":"AGPL-3.0-or-later", "source_url":"<SOURCE_URL env>" }`. This is the AGPL §13 source offer, and the app links to it from Settings → About.

## Server configuration (env)
`DATABASE_URL` (required), `BIND` (default `0.0.0.0:8080`), `WEB_DIR` (default `./web`; the server serves files and falls back to `index.html` for non-`/api` paths), `OFF_ENABLED` (default `true`), `OFF_BASE_URL` (default `https://world.openfoodfacts.org`, overridable for tests), `ADMIN_BOOTSTRAP_USER`, `ADMIN_BOOTSTRAP_PASSWORD`, `HOUSEHOLD_NAME`, `SOURCE_URL`, `RUST_LOG`.
