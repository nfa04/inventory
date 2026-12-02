// SPDX-License-Identifier: AGPL-3.0-or-later
//! Open Food Facts client with a database cache (`off_cache`).
//!
//! Hits are cached forever; misses for 7 days. Network failures are NOT
//! cached, so a flaky connection never poisons the cache.

use std::time::Duration;

use serde::{Deserialize, Serialize};
use serde_json::Value;
use sqlx::PgPool;

/// What the lookup endpoint returns for a product. Never persisted as a product.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ProductHint {
    pub barcode: String,
    pub name: String,
    pub brand: Option<String>,
    pub image_url: Option<String>,
    pub default_unit: String,
}

pub struct Off {
    http: reqwest::Client,
    base_url: String,
    enabled: bool,
}

impl Off {
    pub fn new(base_url: &str, enabled: bool) -> anyhow::Result<Self> {
        // reqwest is built without a bundled TLS provider; use rustls' "ring".
        // Err just means one is already installed (e.g. a second Off in tests).
        let _ = rustls::crypto::ring::default_provider().install_default();
        let http = reqwest::Client::builder()
            .user_agent("HomeInventory/0.1")
            .timeout(Duration::from_secs(5))
            .build()?;
        Ok(Self {
            http,
            base_url: base_url.trim_end_matches('/').to_owned(),
            enabled,
        })
    }

    pub fn enabled(&self) -> bool {
        self.enabled
    }

    /// Cache first, then the network. `None` means "not found (or unreachable)".
    pub async fn lookup(&self, pool: &PgPool, barcode: &str) -> sqlx::Result<Option<ProductHint>> {
        if !self.enabled || !barcode.chars().all(|c| c.is_ascii_digit()) {
            return Ok(None);
        }

        let cached: Option<(bool, Option<Value>)> = sqlx::query_as(
            "SELECT found, payload FROM off_cache
             WHERE barcode = $1 AND (found OR fetched_at > now() - interval '7 days')",
        )
        .bind(barcode)
        .fetch_optional(pool)
        .await?;
        if let Some((found, payload)) = cached {
            if !found {
                return Ok(None);
            }
            if let Some(hint) = payload.and_then(|p| serde_json::from_value(p).ok()) {
                return Ok(Some(hint));
            }
            // Unreadable payload: fall through and refetch.
        }

        let Some(result) = self.fetch(barcode).await else {
            return Ok(None); // unreachable: do not cache
        };
        let payload = result
            .as_ref()
            .map(serde_json::to_value)
            .transpose()
            .ok()
            .flatten();
        sqlx::query(
            "INSERT INTO off_cache (barcode, payload, found, fetched_at) VALUES ($1, $2, $3, now())
             ON CONFLICT (barcode) DO UPDATE
             SET payload = EXCLUDED.payload, found = EXCLUDED.found, fetched_at = now()",
        )
        .bind(barcode)
        .bind(payload)
        .bind(result.is_some())
        .execute(pool)
        .await?;
        Ok(result)
    }

    /// `None` = could not reach OFF; `Some(None)` = OFF says it does not know the code.
    async fn fetch(&self, barcode: &str) -> Option<Option<ProductHint>> {
        let url = format!(
            "{}/api/v2/product/{barcode}?fields=product_name,brands,image_front_small_url,quantity",
            self.base_url
        );
        let resp = match self.http.get(url).send().await {
            Ok(r) => r,
            Err(e) => {
                tracing::warn!(error = %e, "open food facts unreachable");
                return None;
            }
        };
        if resp.status() == reqwest::StatusCode::NOT_FOUND {
            return Some(None);
        }
        if !resp.status().is_success() {
            tracing::warn!(status = %resp.status(), "open food facts error");
            return None;
        }
        let body: Value = resp.json().await.ok()?;
        Some(parse_off(barcode, &body))
    }
}

fn parse_off(barcode: &str, body: &Value) -> Option<ProductHint> {
    if body.get("status").and_then(Value::as_i64) == Some(0) {
        return None;
    }
    let product = body.get("product")?;
    let text = |key: &str| {
        product
            .get(key)
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_owned)
    };
    let name = text("product_name")?;
    Some(ProductHint {
        barcode: barcode.to_owned(),
        name,
        // OFF gives "Brand A, Brand B"; the first is the main brand.
        brand: text("brands").map(|b| b.split(',').next().unwrap_or(&b).trim().to_owned()),
        image_url: text("image_front_small_url"),
        default_unit: unit_from_quantity(text("quantity").as_deref()),
    })
}

/// "400 g" -> "g", "1.5l" -> "l", anything else -> "pcs".
fn unit_from_quantity(q: Option<&str>) -> String {
    let unit: String = q
        .unwrap_or("")
        .trim()
        .chars()
        .rev()
        .take_while(|c| c.is_ascii_alphabetic())
        .collect::<Vec<_>>()
        .into_iter()
        .rev()
        .collect::<String>()
        .to_ascii_lowercase();
    match unit.as_str() {
        "g" | "kg" | "ml" | "l" => unit,
        _ => "pcs".into(),
    }
}
