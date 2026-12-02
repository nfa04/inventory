// SPDX-License-Identifier: AGPL-3.0-or-later
//! Push/pull logic for the offline-first sync protocol (see docs/CONTRACT.md).

use serde::{Deserialize, Serialize, de::DeserializeOwned};
use serde_json::Value;
use sqlx::{Acquire, AssertSqlSafe, PgConnection, PgPool};
use time::{Date, OffsetDateTime};
use uuid::Uuid;

use crate::{
    auth::AuthUser,
    db,
    error::{AppError, AppResult},
    routes::users::list_users,
    wire::{self, ts},
};

const MAX_OPS_PER_PUSH: usize = 1000;

// ---------------------------------------------------------------- push types

#[derive(Debug, Deserialize)]
pub struct PushRequest {
    pub ops: Vec<Op>,
}

#[derive(Debug, Deserialize)]
pub struct Op {
    pub op_id: String,
    pub entity: String,
    pub kind: String,
    pub data: Value,
}

#[derive(Debug, Serialize)]
pub struct OpResult {
    pub op_id: String,
    pub status: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub code: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub merged_into: Option<Uuid>,
}

#[derive(Debug, Serialize)]
pub struct PushResponse {
    pub results: Vec<OpResult>,
}

/// Successful outcome of one op.
enum Outcome {
    Ok,
    Merged(Uuid),
}

/// Why one op did not succeed. `Reject` only affects that op (its savepoint is
/// rolled back); `Db` is a real database failure and aborts the whole request.
enum OpFail {
    Reject { code: &'static str, message: String },
    Db(sqlx::Error),
}

impl From<sqlx::Error> for OpFail {
    fn from(e: sqlx::Error) -> Self {
        OpFail::Db(e)
    }
}

fn reject<T>(code: &'static str, message: impl Into<String>) -> Result<T, OpFail> {
    Err(OpFail::Reject { code, message: message.into() })
}

type OpOutcome = Result<Outcome, OpFail>;

// ---------------------------------------------------------------------- push

/// Apply a batch of ops in order, in ONE transaction.
///
/// Each op runs inside its own savepoint, so a rejected op (or a unique-index
/// violation) is undone without aborting the others.
pub async fn push(pool: &PgPool, user: &AuthUser, ops: Vec<Op>) -> AppResult<PushResponse> {
    if ops.len() > MAX_OPS_PER_PUSH {
        return Err(AppError::Validation(format!("at most {MAX_OPS_PER_PUSH} ops per push")));
    }
    let mut tx = pool.begin().await?;
    // Must come before any nextval(): see db::lock_household.
    db::lock_household(&mut tx, user.household_id).await?;

    let mut results = Vec::with_capacity(ops.len());
    for op in ops {
        let mut savepoint = (&mut *tx).begin().await?;
        let outcome = apply_op(&mut savepoint, user, &op).await;
        let result = match outcome {
            Ok(Outcome::Ok) => {
                savepoint.commit().await?; // releases the savepoint
                OpResult { op_id: op.op_id, status: "ok", code: None, message: None, merged_into: None }
            }
            Ok(Outcome::Merged(target)) => {
                savepoint.commit().await?;
                OpResult { op_id: op.op_id, status: "merged", code: None, message: None, merged_into: Some(target) }
            }
            Err(OpFail::Reject { code, message }) => {
                savepoint.rollback().await?;
                rejected(op.op_id, code, message)
            }
            Err(OpFail::Db(e)) if is_unique_violation(&e) => {
                // A race we did not pre-check; treat as the only unique index
                // clients can trip: location code (or product barcode).
                savepoint.rollback().await?;
                rejected(op.op_id, "code_conflict", "a unique value is already in use".into())
            }
            Err(OpFail::Db(e)) => return Err(e.into()), // dropping tx rolls everything back
        };
        results.push(result);
    }
    tx.commit().await?;
    Ok(PushResponse { results })
}

fn rejected(op_id: String, code: &'static str, message: String) -> OpResult {
    OpResult { op_id, status: "rejected", code: Some(code.into()), message: Some(message), merged_into: None }
}

fn is_unique_violation(e: &sqlx::Error) -> bool {
    e.as_database_error().is_some_and(|d| d.is_unique_violation())
}

async fn apply_op(conn: &mut PgConnection, user: &AuthUser, op: &Op) -> OpOutcome {
    let data = op.data.clone();
    match (op.entity.as_str(), op.kind.as_str()) {
        ("location", "upsert") => upsert_location(conn, user, parse(data)?).await,
        ("product", "upsert") => upsert_product(conn, user, parse(data)?).await,
        ("item", "upsert") => upsert_item(conn, user, parse(data)?).await,
        ("location", "delete") => delete_row(conn, user, "locations", parse(data)?).await,
        ("product", "delete") => delete_row(conn, user, "products", parse(data)?).await,
        ("item", "delete") => delete_row(conn, user, "items", parse(data)?).await,
        ("adjustment", "create") => create_adjustment(conn, user, parse(data)?).await,
        _ => reject("validation", format!("unsupported op {}/{}", op.entity, op.kind)),
    }
}

fn parse<T: DeserializeOwned>(data: Value) -> Result<T, OpFail> {
    serde_json::from_value(data)
        .or_else(|e| reject("validation", format!("bad op data: {e}")))
}

/// Existing row's (household, updated_at), locked for the rest of the transaction.
async fn existing_stamp(
    conn: &mut PgConnection,
    table: &str,
    id: Uuid,
) -> sqlx::Result<Option<(Uuid, OffsetDateTime)>> {
    // `table` is always one of our own string literals, never user input.
    sqlx::query_as(AssertSqlSafe(format!("SELECT household_id, updated_at FROM {table} WHERE id = $1 FOR UPDATE")))
        .bind(id)
        .fetch_optional(conn)
        .await
}

fn clean(s: Option<String>) -> Option<String> {
    s.map(|s| s.trim().to_owned()).filter(|s| !s.is_empty())
}

// ------------------------------------------------------------------- delete

#[derive(Deserialize)]
struct DeleteIn {
    id: Uuid,
    #[serde(with = "ts")]
    updated_at: OffsetDateTime,
}

/// Soft delete (tombstone). Same last-writer-wins rule as upserts: an older
/// delete cannot kill a newer edit. Deleting an unknown id is a no-op.
async fn delete_row(conn: &mut PgConnection, user: &AuthUser, table: &str, d: DeleteIn) -> OpOutcome {
    let Some((household, stored)) = existing_stamp(conn, table, d.id).await? else {
        return Ok(Outcome::Ok);
    };
    if household != user.household_id {
        return reject("not_found", "no such row");
    }
    if d.updated_at < stored {
        return Ok(Outcome::Ok);
    }
    let rev = db::next_rev(conn).await?;
    sqlx::query(AssertSqlSafe(format!(
        "UPDATE {table} SET deleted_at = COALESCE(deleted_at, now()), updated_at = $2, rev = $3 WHERE id = $1"
    )))
    .bind(d.id)
    .bind(d.updated_at)
    .bind(rev)
    .execute(conn)
    .await?;
    Ok(Outcome::Ok)
}

// ---------------------------------------------------------------- locations

#[derive(Deserialize)]
struct LocationIn {
    id: Uuid,
    #[serde(default)]
    parent_id: Option<Uuid>,
    name: String,
    #[serde(default)]
    code: Option<String>,
    #[serde(default)]
    sort: i32,
    #[serde(with = "ts")]
    updated_at: OffsetDateTime,
    #[serde(default, with = "ts::option")]
    deleted_at: Option<OffsetDateTime>,
}

/// Last-writer-wins upsert: the row with the newest client `updated_at` wins,
/// regardless of the order the pushes arrive in (devices may sync days apart).
/// An older change is silently ignored (still `ok`); the next pull gives the
/// client the winning version.
async fn upsert_location(conn: &mut PgConnection, user: &AuthUser, l: LocationIn) -> OpOutcome {
    let hh = user.household_id;
    let existing = existing_stamp(conn, "locations", l.id).await?;
    if let Some((owner, stored)) = existing {
        if owner != hh {
            return reject("validation", "id belongs to another household");
        }
        if l.updated_at < stored {
            return Ok(Outcome::Ok);
        }
    }
    let name = l.name.trim().to_owned();
    if name.is_empty() {
        return reject("validation", "name must not be empty");
    }
    let code = clean(l.code);

    if let Some(parent) = l.parent_id {
        check_parent(conn, hh, l.id, parent).await?;
    }
    if let (Some(code), None) = (&code, l.deleted_at) {
        let taken: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM locations
             WHERE household_id = $1 AND code = $2 AND deleted_at IS NULL AND id <> $3)",
        )
        .bind(hh)
        .bind(code)
        .bind(l.id)
        .fetch_one(&mut *conn)
        .await?;
        if taken {
            return reject("code_conflict", format!("code {code} is already used by another location"));
        }
    }

    let rev = db::next_rev(conn).await?;
    let sql = if existing.is_some() {
        "UPDATE locations SET parent_id = $3, name = $4, code = $5, sort = $6,
                updated_at = $7, deleted_at = $8, rev = $9
         WHERE id = $1 AND household_id = $2"
    } else {
        "INSERT INTO locations (id, household_id, parent_id, name, code, sort, updated_at, deleted_at, rev)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9)"
    };
    sqlx::query(sql)
        .bind(l.id)
        .bind(hh)
        .bind(l.parent_id)
        .bind(name)
        .bind(code)
        .bind(l.sort)
        .bind(l.updated_at)
        .bind(l.deleted_at)
        .bind(rev)
        .execute(conn)
        .await?;
    Ok(Outcome::Ok)
}

/// The parent must exist in this household, and walking up from it must never
/// reach the location itself (that would be a cycle in the tree).
async fn check_parent(conn: &mut PgConnection, hh: Uuid, id: Uuid, parent: Uuid) -> Result<(), OpFail> {
    let mut current = Some(parent);
    for _ in 0..200 {
        let Some(node) = current else { return Ok(()) };
        if node == id {
            return reject("validation", "a location cannot be inside itself");
        }
        let row: Option<Option<Uuid>> =
            sqlx::query_scalar("SELECT parent_id FROM locations WHERE id = $1 AND household_id = $2")
                .bind(node)
                .bind(hh)
                .fetch_optional(&mut *conn)
                .await?;
        match row {
            None => return reject("validation", "unknown parent_id"),
            Some(next) => current = next,
        }
    }
    reject("validation", "location tree too deep")
}

// ----------------------------------------------------------------- products

#[derive(Deserialize)]
struct ProductIn {
    id: Uuid,
    #[serde(default)]
    barcode: Option<String>,
    name: String,
    #[serde(default)]
    brand: Option<String>,
    #[serde(default)]
    image_url: Option<String>,
    #[serde(default)]
    default_unit: Option<String>,
    #[serde(default)]
    source: Option<String>,
    #[serde(with = "ts")]
    updated_at: OffsetDateTime,
    #[serde(default, with = "ts::option")]
    deleted_at: Option<OffsetDateTime>,
}

/// Product upsert with the barcode merge.
///
/// Two phones can create the same barcode offline, each with its own client
/// generated id. The first to arrive keeps the barcode. The second is stored
/// as a tombstone pointing at the first (`merged_into`), and any items that
/// already used the second id are re-pointed. The result `merged` tells the
/// client; pull then delivers the tombstone and the re-pointed items.
async fn upsert_product(conn: &mut PgConnection, user: &AuthUser, p: ProductIn) -> OpOutcome {
    let hh = user.household_id;
    let existing: Option<(Uuid, OffsetDateTime, Option<Uuid>)> = sqlx::query_as(
        "SELECT household_id, updated_at, merged_into FROM products WHERE id = $1 FOR UPDATE",
    )
    .bind(p.id)
    .fetch_optional(&mut *conn)
    .await?;
    if let Some((owner, stored, merged_into)) = existing {
        if owner != hh {
            return reject("validation", "id belongs to another household");
        }
        // A merged product stays merged; re-pushing it must not resurrect it.
        if let Some(target) = merged_into {
            return Ok(Outcome::Merged(target));
        }
        if p.updated_at < stored {
            return Ok(Outcome::Ok);
        }
    }

    let name = p.name.trim().to_owned();
    if name.is_empty() {
        return reject("validation", "name must not be empty");
    }
    let source = p.source.clone().unwrap_or_else(|| "manual".into());
    if source != "off" && source != "manual" {
        return reject("validation", "source must be 'off' or 'manual'");
    }
    let barcode = clean(p.barcode.clone());
    let default_unit = clean(p.default_unit.clone()).unwrap_or_else(|| "pcs".into());

    // Is the barcode already used by a different, live product?
    let holder: Option<Uuid> = match (&barcode, p.deleted_at) {
        (Some(code), None) => {
            sqlx::query_scalar(
                "SELECT id FROM products
                 WHERE household_id = $1 AND barcode = $2 AND deleted_at IS NULL AND id <> $3",
            )
            .bind(hh)
            .bind(code)
            .bind(p.id)
            .fetch_optional(&mut *conn)
            .await?
        }
        _ => None,
    };

    let rev = db::next_rev(conn).await?;
    let fields = ProductFields { name, barcode, default_unit, source };
    let exists = existing.is_some();
    match holder {
        // The barcode belongs to another live product: merge into it. This
        // covers a brand-new id (the contract case) and also an existing id
        // whose barcode was edited to a taken value (we merge rather than
        // lose the edit).
        Some(target) => {
            save_product(conn, hh, exists, &p, &fields, rev, Some(target)).await?;
            // nextval is evaluated per row; we still hold the household lock.
            sqlx::query(
                "UPDATE items SET product_id = $1, rev = nextval('change_seq'), updated_at = now()
                 WHERE product_id = $2 AND household_id = $3",
            )
            .bind(target)
            .bind(p.id)
            .bind(hh)
            .execute(conn)
            .await?;
            Ok(Outcome::Merged(target))
        }
        None => {
            save_product(conn, hh, exists, &p, &fields, rev, None).await?;
            Ok(Outcome::Ok)
        }
    }
}

/// The validated, cleaned product fields.
struct ProductFields {
    name: String,
    barcode: Option<String>,
    default_unit: String,
    source: String,
}

/// INSERT or UPDATE one product row.
async fn save_product(
    conn: &mut PgConnection,
    hh: Uuid,
    exists: bool,
    p: &ProductIn,
    f: &ProductFields,
    rev: i64,
    merged_into: Option<Uuid>,
) -> sqlx::Result<()> {
    // A merged product is a tombstone: deleted_at = now().
    let deleted_at = if merged_into.is_some() { Some(OffsetDateTime::now_utc()) } else { p.deleted_at };
    let sql = if exists {
        "UPDATE products SET barcode = $3, name = $4, brand = $5, image_url = $6, default_unit = $7,
                source = $8, merged_into = $9, updated_at = $10, deleted_at = $11, rev = $12
         WHERE id = $1 AND household_id = $2"
    } else {
        "INSERT INTO products (id, household_id, barcode, name, brand, image_url, default_unit,
                               source, merged_into, updated_at, deleted_at, rev)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12)"
    };
    sqlx::query(sql)
        .bind(p.id)
        .bind(hh)
        .bind(&f.barcode)
        .bind(&f.name)
        .bind(clean(p.brand.clone()))
        .bind(clean(p.image_url.clone()))
        .bind(&f.default_unit)
        .bind(&f.source)
        .bind(merged_into)
        .bind(p.updated_at)
        .bind(deleted_at)
        .bind(rev)
        .execute(conn)
        .await?;
    Ok(())
}

// -------------------------------------------------------------------- items

/// Note there is deliberately no `quantity` field: serde ignores it if a
/// client sends one. Quantity only changes through adjustments.
#[derive(Deserialize)]
struct ItemIn {
    id: Uuid,
    product_id: Uuid,
    location_id: Uuid,
    #[serde(default)]
    unit: Option<String>,
    #[serde(default, with = "wire::date::option")]
    expires_on: Option<Date>,
    #[serde(default)]
    note: Option<String>,
    #[serde(with = "ts")]
    updated_at: OffsetDateTime,
    #[serde(default, with = "ts::option")]
    deleted_at: Option<OffsetDateTime>,
}

async fn upsert_item(conn: &mut PgConnection, user: &AuthUser, i: ItemIn) -> OpOutcome {
    let hh = user.household_id;
    let existing = existing_stamp(conn, "items", i.id).await?;
    if let Some((owner, stored)) = existing {
        if owner != hh {
            return reject("validation", "id belongs to another household");
        }
        if i.updated_at < stored {
            return Ok(Outcome::Ok);
        }
    }

    let product_id = resolve_product(conn, hh, i.product_id).await?;
    let location_ok: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM locations WHERE id = $1 AND household_id = $2)",
    )
    .bind(i.location_id)
    .bind(hh)
    .fetch_one(&mut *conn)
    .await?;
    if !location_ok {
        return reject("validation", "unknown location_id");
    }

    let unit = clean(i.unit).unwrap_or_else(|| "pcs".into());
    let rev = db::next_rev(conn).await?;
    let sql = if existing.is_some() {
        // quantity is intentionally not touched here.
        "UPDATE items SET product_id = $3, location_id = $4, unit = $5, expires_on = $6,
                note = $7, updated_at = $8, deleted_at = $9, rev = $10
         WHERE id = $1 AND household_id = $2"
    } else {
        "INSERT INTO items (id, household_id, product_id, location_id, unit, expires_on, note,
                            updated_at, deleted_at, rev, quantity, added_by)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, 0, $11)"
    };
    let mut q = sqlx::query(sql)
        .bind(i.id)
        .bind(hh)
        .bind(product_id)
        .bind(i.location_id)
        .bind(unit)
        .bind(i.expires_on)
        .bind(clean(i.note))
        .bind(i.updated_at)
        .bind(i.deleted_at)
        .bind(rev);
    if existing.is_none() {
        q = q.bind(user.id); // added_by is always the caller, never client supplied
    }
    q.execute(conn).await?;
    Ok(Outcome::Ok)
}

/// Follow `merged_into` links so items never point at a merged-away product.
async fn resolve_product(conn: &mut PgConnection, hh: Uuid, start: Uuid) -> Result<Uuid, OpFail> {
    let mut current = start;
    for _ in 0..16 {
        let row: Option<(Uuid, Option<Uuid>)> =
            sqlx::query_as("SELECT household_id, merged_into FROM products WHERE id = $1")
                .bind(current)
                .fetch_optional(&mut *conn)
                .await?;
        match row {
            Some((owner, merged_into)) if owner == hh => match merged_into {
                Some(next) => current = next,
                None => return Ok(current),
            },
            _ => return reject("validation", "unknown product_id"),
        }
    }
    reject("validation", "merge chain too long")
}

// -------------------------------------------------------------- adjustments

#[derive(Deserialize)]
struct AdjustmentIn {
    id: Uuid,
    item_id: Uuid,
    delta: f64,
    #[serde(with = "ts")]
    at: OffsetDateTime,
}

/// Quantity changes are deltas, never absolute values, so two people adding
/// stock offline at the same time both count. The adjustment id makes a retry
/// (e.g. the response was lost) harmless.
async fn create_adjustment(conn: &mut PgConnection, user: &AuthUser, a: AdjustmentIn) -> OpOutcome {
    if !a.delta.is_finite() || a.delta.abs() >= 1e9 {
        return reject("validation", "delta out of range");
    }
    let already: bool = sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM item_adjustments WHERE id = $1)")
        .bind(a.id)
        .fetch_one(&mut *conn)
        .await?;
    if already {
        return Ok(Outcome::Ok);
    }
    let item_ok: Option<Uuid> =
        sqlx::query_scalar("SELECT id FROM items WHERE id = $1 AND household_id = $2 FOR UPDATE")
            .bind(a.item_id)
            .bind(user.household_id)
            .fetch_optional(&mut *conn)
            .await?;
    if item_ok.is_none() {
        return reject("item_missing", "item does not exist");
    }

    let rev = db::next_rev(conn).await?;
    sqlx::query(
        "INSERT INTO item_adjustments (id, household_id, item_id, delta, user_id, at, rev)
         VALUES ($1, $2, $3, $4::float8::numeric, $5, $6, $7)",
    )
    .bind(a.id)
    .bind(user.household_id)
    .bind(a.item_id)
    .bind(a.delta)
    .bind(user.id)
    .bind(a.at)
    .bind(rev)
    .execute(&mut *conn)
    .await?;

    // The item changed too, so it needs a new rev to be pulled.
    let item_rev = db::next_rev(conn).await?;
    sqlx::query(
        "UPDATE items SET quantity = quantity + $2::float8::numeric, rev = $3, updated_at = now()
         WHERE id = $1",
    )
    .bind(a.item_id)
    .bind(a.delta)
    .bind(item_rev)
    .execute(conn)
    .await?;
    Ok(Outcome::Ok)
}

// --------------------------------------------------------------------- pull

#[derive(Debug, Serialize)]
pub struct PullResponse {
    pub locations: Vec<wire::Location>,
    pub products: Vec<wire::Product>,
    pub items: Vec<wire::Item>,
    pub adjustments: Vec<wire::Adjustment>,
    pub users: Vec<wire::User>,
    pub next_since: i64,
    pub has_more: bool,
}

/// All household rows with `rev > since`, ordered by rev across the four
/// tables, at most `limit` rows in total.
///
/// Every table is read inside one REPEATABLE READ transaction, i.e. from a
/// single snapshot. Without that, the items query could see a commit that the
/// earlier locations query missed, and `next_since` would then skip the
/// location forever.
pub async fn pull(pool: &PgPool, user: &AuthUser, since: i64, limit: i64) -> AppResult<PullResponse> {
    let hh = user.household_id;
    let fetch = limit + 1; // one extra row tells us whether there is more
    let mut tx = pool.begin().await?;
    sqlx::query("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")
        .execute(&mut *tx)
        .await?;

    let mut locations: Vec<wire::Location> = sqlx::query_as(AssertSqlSafe(format!(
        "SELECT {} FROM locations WHERE household_id = $1 AND rev > $2 ORDER BY rev LIMIT $3",
        wire::LOCATION_COLS
    )))
    .bind(hh).bind(since).bind(fetch)
    .fetch_all(&mut *tx).await?;
    let mut products: Vec<wire::Product> = sqlx::query_as(AssertSqlSafe(format!(
        "SELECT {} FROM products WHERE household_id = $1 AND rev > $2 ORDER BY rev LIMIT $3",
        wire::PRODUCT_COLS
    )))
    .bind(hh).bind(since).bind(fetch)
    .fetch_all(&mut *tx).await?;
    let mut items: Vec<wire::Item> = sqlx::query_as(AssertSqlSafe(format!(
        "SELECT {} FROM items WHERE household_id = $1 AND rev > $2 ORDER BY rev LIMIT $3",
        wire::ITEM_COLS
    )))
    .bind(hh).bind(since).bind(fetch)
    .fetch_all(&mut *tx).await?;
    let mut adjustments: Vec<wire::Adjustment> = sqlx::query_as(AssertSqlSafe(format!(
        "SELECT {} FROM item_adjustments WHERE household_id = $1 AND rev > $2 ORDER BY rev LIMIT $3",
        wire::ADJUSTMENT_COLS
    )))
    .bind(hh).bind(since).bind(fetch)
    .fetch_all(&mut *tx).await?;
    let users = list_users(&mut tx, hh).await?;
    tx.commit().await?;

    // Merge the four per-table lists by rev (revs are unique) and cut at `limit`.
    let mut revs: Vec<i64> = locations.iter().map(|r| r.rev)
        .chain(products.iter().map(|r| r.rev))
        .chain(items.iter().map(|r| r.rev))
        .chain(adjustments.iter().map(|r| r.rev))
        .collect();
    revs.sort_unstable();
    let limit = limit as usize;
    let has_more = revs.len() > limit;
    let next_since = if has_more {
        revs[limit - 1]
    } else {
        revs.last().copied().unwrap_or(since)
    };
    locations.retain(|r| r.rev <= next_since);
    products.retain(|r| r.rev <= next_since);
    items.retain(|r| r.rev <= next_since);
    adjustments.retain(|r| r.rev <= next_since);

    Ok(PullResponse { locations, products, items, adjustments, users, next_since, has_more })
}
