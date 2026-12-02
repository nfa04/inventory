// SPDX-License-Identifier: AGPL-3.0-or-later
use axum::{Json, extract::State};
use serde::Deserialize;

use crate::{
    ApiJson, ApiQuery, AppState,
    auth::AuthUser,
    error::AppResult,
    sync::{self, PullResponse, PushRequest, PushResponse},
};

pub async fn push(
    State(state): State<AppState>,
    user: AuthUser,
    ApiJson(req): ApiJson<PushRequest>,
) -> AppResult<Json<PushResponse>> {
    Ok(Json(sync::push(&state.pool, &user, req.ops).await?))
}

#[derive(Deserialize)]
pub struct PullParams {
    since: Option<i64>,
    limit: Option<i64>,
}

pub async fn pull(
    State(state): State<AppState>,
    user: AuthUser,
    ApiQuery(params): ApiQuery<PullParams>,
) -> AppResult<Json<PullResponse>> {
    let since = params.since.unwrap_or(0).max(0);
    let limit = params.limit.unwrap_or(500).clamp(1, 1000);
    Ok(Json(sync::pull(&state.pool, &user, since, limit).await?))
}
