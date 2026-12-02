// SPDX-License-Identifier: AGPL-3.0-or-later
//! Database helpers: pool, the per-household write lock, and revision numbers.

use sqlx::{PgConnection, PgPool, postgres::PgPoolOptions};
use uuid::Uuid;

use crate::{auth, config::Config};

/// Small pool on purpose: this is a homelab server with a handful of users.
pub async fn connect(database_url: &str) -> anyhow::Result<PgPool> {
    Ok(PgPoolOptions::new()
        .max_connections(5)
        .connect(database_url)
        .await?)
}

/// Take the household's write lock for the rest of the current transaction.
///
/// WHY: `rev` values come from a global sequence, and clients pull with
/// `rev > since`. A sequence hands out numbers in call order, not commit
/// order: transaction A could get rev 10, transaction B rev 11, B commits
/// first, a client pulls and sees 11 (so `since = 11`), then A commits rev 10
/// and the client never sees it. If every writer takes this lock BEFORE
/// calling `next_rev` and holds it until commit, then within one household
/// rev order always equals commit order and that cannot happen.
///
/// `pg_advisory_xact_lock` is released automatically on commit/rollback.
pub async fn lock_household(conn: &mut PgConnection, household_id: Uuid) -> sqlx::Result<()> {
    // Advisory locks are keyed by a 64-bit integer; fold the uuid into one.
    let key = household_id.as_u128() as i64;
    sqlx::query("SELECT pg_advisory_xact_lock($1)")
        .bind(key)
        .execute(conn)
        .await?;
    Ok(())
}

/// Next global revision number. Call only after `lock_household`.
pub async fn next_rev(conn: &mut PgConnection) -> sqlx::Result<i64> {
    sqlx::query_scalar("SELECT nextval('change_seq')")
        .fetch_one(conn)
        .await
}

/// If there are no users yet and bootstrap credentials are configured,
/// create the household and the first admin.
pub async fn bootstrap_admin(pool: &PgPool, config: &Config) -> anyhow::Result<()> {
    let (Some(user), Some(password)) = (
        config.admin_bootstrap_user.as_deref(),
        config.admin_bootstrap_password.as_deref(),
    ) else {
        return Ok(());
    };
    let count: i64 = sqlx::query_scalar("SELECT count(*) FROM users")
        .fetch_one(pool)
        .await?;
    if count > 0 {
        return Ok(());
    }
    let hash = auth::hash_password(password.to_owned()).await?;
    let household_id = Uuid::now_v7();
    let mut tx = pool.begin().await?;
    sqlx::query("INSERT INTO households (id, name) VALUES ($1, $2)")
        .bind(household_id)
        .bind(&config.household_name)
        .execute(&mut *tx)
        .await?;
    sqlx::query(
        "INSERT INTO users (id, household_id, username, password_hash, role)
         VALUES ($1, $2, $3, $4, 'admin')",
    )
    .bind(Uuid::now_v7())
    .bind(household_id)
    .bind(user)
    .bind(hash)
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    tracing::info!(%user, "bootstrapped household and admin user");
    Ok(())
}
