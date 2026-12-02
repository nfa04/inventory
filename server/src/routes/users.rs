// SPDX-License-Identifier: AGPL-3.0-or-later
use axum::{
    Json,
    extract::{Path, State},
    http::StatusCode,
};
use serde::Deserialize;
use sqlx::PgConnection;
use uuid::Uuid;

use crate::{
    ApiJson, AppState,
    auth::{self, AuthUser},
    error::{AppError, AppResult},
    wire::User,
};

const MIN_PASSWORD_LEN: usize = 8;

/// All users of a household (also used by sync pull).
pub async fn list_users(conn: &mut PgConnection, household_id: Uuid) -> sqlx::Result<Vec<User>> {
    sqlx::query_as(
        "SELECT id, username, role, disabled FROM users WHERE household_id = $1 ORDER BY username",
    )
    .bind(household_id)
    .fetch_all(conn)
    .await
}

pub async fn list(State(state): State<AppState>, user: AuthUser) -> AppResult<Json<Vec<User>>> {
    let mut conn = state.pool.acquire().await?;
    Ok(Json(list_users(&mut conn, user.household_id).await?))
}

#[derive(Deserialize)]
pub struct CreateUser {
    username: String,
    password: String,
    role: String,
}

fn check_role(role: &str) -> AppResult<()> {
    match role {
        "admin" | "member" => Ok(()),
        _ => Err(AppError::Validation(
            "role must be 'admin' or 'member'".into(),
        )),
    }
}

fn check_password(password: &str) -> AppResult<()> {
    if password.chars().count() < MIN_PASSWORD_LEN {
        return Err(AppError::Validation(format!(
            "password must be at least {MIN_PASSWORD_LEN} characters"
        )));
    }
    Ok(())
}

pub async fn create(
    State(state): State<AppState>,
    caller: AuthUser,
    ApiJson(req): ApiJson<CreateUser>,
) -> AppResult<(StatusCode, Json<User>)> {
    if !caller.is_admin {
        return Err(AppError::Forbidden);
    }
    let username = req.username.trim().to_owned();
    if username.is_empty() || username.len() > 64 {
        return Err(AppError::Validation(
            "username must be 1-64 characters".into(),
        ));
    }
    check_role(&req.role)?;
    check_password(&req.password)?;
    let hash = auth::hash_password(req.password).await?;

    let id = Uuid::now_v7();
    let result = sqlx::query(
        "INSERT INTO users (id, household_id, username, password_hash, role)
         VALUES ($1, $2, $3, $4, $5)",
    )
    .bind(id)
    .bind(caller.household_id)
    .bind(&username)
    .bind(hash)
    .bind(&req.role)
    .execute(&state.pool)
    .await;
    match result {
        Ok(_) => {}
        Err(e)
            if e.as_database_error()
                .is_some_and(|d| d.is_unique_violation()) =>
        {
            return Err(AppError::Conflict("username already taken".into()));
        }
        Err(e) => return Err(e.into()),
    }
    Ok((
        StatusCode::CREATED,
        Json(User {
            id,
            username,
            role: req.role,
            disabled: false,
        }),
    ))
}

#[derive(Deserialize)]
pub struct UpdateUser {
    password: Option<String>,
    role: Option<String>,
    disabled: Option<bool>,
}

/// Admins may change anything; anyone may change their own password only.
pub async fn update(
    State(state): State<AppState>,
    caller: AuthUser,
    Path(id): Path<Uuid>,
    ApiJson(req): ApiJson<UpdateUser>,
) -> AppResult<Json<User>> {
    if !caller.is_admin && (caller.id != id || req.role.is_some() || req.disabled.is_some()) {
        return Err(AppError::Forbidden);
    }
    if let Some(role) = &req.role {
        check_role(role)?;
    }
    let new_hash = match req.password {
        Some(p) => {
            check_password(&p)?;
            Some(auth::hash_password(p).await?)
        }
        None => None,
    };

    let mut tx = state.pool.begin().await?;
    let updated: Option<User> = sqlx::query_as(
        "UPDATE users SET password_hash = COALESCE($3, password_hash),
                          role = COALESCE($4, role),
                          disabled = COALESCE($5, disabled)
         WHERE id = $1 AND household_id = $2
         RETURNING id, username, role, disabled",
    )
    .bind(id)
    .bind(caller.household_id)
    .bind(new_hash)
    .bind(req.role)
    .bind(req.disabled)
    .fetch_optional(&mut *tx)
    .await?;
    let user = updated.ok_or(AppError::NotFound)?;

    // Never lock everyone out: at least one enabled admin must remain.
    let admins: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM users WHERE household_id = $1 AND role = 'admin' AND NOT disabled",
    )
    .bind(caller.household_id)
    .fetch_one(&mut *tx)
    .await?;
    if admins == 0 {
        return Err(AppError::Validation(
            "at least one enabled admin is required".into(),
        ));
    }

    // A disabled user loses all sessions immediately.
    if user.disabled {
        sqlx::query("DELETE FROM sessions WHERE user_id = $1")
            .bind(id)
            .execute(&mut *tx)
            .await?;
    }
    tx.commit().await?;
    Ok(Json(user))
}
