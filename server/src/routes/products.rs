// SPDX-License-Identifier: AGPL-3.0-or-later
use axum::{
    Json,
    extract::{Path, State},
};
use serde_json::{Value, json};

use crate::{AppState, auth::AuthUser, error::AppResult};

/// Lookup order: household product, then the OFF cache / OFF itself.
/// This endpoint never creates a product; clients do that through sync.
pub async fn lookup(
    State(state): State<AppState>,
    user: AuthUser,
    Path(barcode): Path<String>,
) -> AppResult<Json<Value>> {
    let barcode = barcode.trim().to_owned();

    let own: Option<(String, Option<String>, Option<String>, String)> = sqlx::query_as(
        "SELECT name, brand, image_url, default_unit FROM products
         WHERE household_id = $1 AND barcode = $2 AND deleted_at IS NULL",
    )
    .bind(user.household_id)
    .bind(&barcode)
    .fetch_optional(&state.pool)
    .await?;
    if let Some((name, brand, image_url, default_unit)) = own {
        return Ok(Json(json!({
            "found": true,
            "source": "household",
            "product": { "barcode": barcode, "name": name, "brand": brand,
                         "image_url": image_url, "default_unit": default_unit },
        })));
    }

    match state.off.lookup(&state.pool, &barcode).await? {
        Some(hint) => Ok(Json(
            json!({ "found": true, "source": "off", "product": hint }),
        )),
        None => Ok(Json(json!({ "found": false }))),
    }
}
