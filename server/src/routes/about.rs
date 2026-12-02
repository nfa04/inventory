// SPDX-License-Identifier: AGPL-3.0-or-later
use axum::{Json, extract::State};
use serde_json::{Value, json};

use crate::AppState;

/// AGPL section 13 source offer: tells every user where the source lives.
pub async fn about(State(state): State<AppState>) -> Json<Value> {
    Json(json!({
        "name": "home-inventory",
        "version": env!("CARGO_PKG_VERSION"),
        "license": "AGPL-3.0-or-later",
        "source_url": state.config.source_url,
    }))
}
