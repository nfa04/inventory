// SPDX-License-Identifier: AGPL-3.0-or-later
use axum::{Json, extract::State, http::StatusCode};
use serde::Deserialize;
use serde_json::{Value, json};
use uuid::Uuid;

use crate::{
    ApiJson, AppState,
    auth::{self, AuthUser},
    error::{AppError, AppResult},
    wire::User,
};

#[derive(Deserialize)]
pub struct LoginRequest {
    username: String,
    password: String,
}

pub async fn login(
    State(state): State<AppState>,
    ApiJson(req): ApiJson<LoginRequest>,
) -> AppResult<Json<Value>> {
    let row: Option<(Uuid, Uuid, String, String, bool, String)> = sqlx::query_as(
        "SELECT id, household_id, username, role, disabled, password_hash FROM users WHERE username = $1",
    )
    .bind(&req.username)
    .fetch_optional(&state.pool)
    .await?;
    let (id, household_id, username, role, disabled, hash) = row.ok_or(AppError::Unauthorized)?;
    if disabled || !auth::verify_password(req.password, hash).await {
        return Err(AppError::Unauthorized);
    }

    let (token, token_hash) = auth::new_token();
    sqlx::query("INSERT INTO sessions (token_hash, user_id) VALUES ($1, $2)")
        .bind(token_hash)
        .bind(id)
        .execute(&state.pool)
        .await?;
    let user = User {
        id,
        username,
        role,
        disabled,
    };
    Ok(Json(
        json!({ "token": token, "user": user, "household_id": household_id }),
    ))
}

pub async fn logout(State(state): State<AppState>, user: AuthUser) -> AppResult<StatusCode> {
    sqlx::query("DELETE FROM sessions WHERE token_hash = $1")
        .bind(&user.token_hash)
        .execute(&state.pool)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

pub async fn me(State(state): State<AppState>, user: AuthUser) -> AppResult<Json<Value>> {
    let me: User = sqlx::query_as("SELECT id, username, role, disabled FROM users WHERE id = $1")
        .bind(user.id)
        .fetch_one(&state.pool)
        .await?;
    Ok(Json(
        json!({ "user": me, "household_id": user.household_id }),
    ))
}
