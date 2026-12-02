// SPDX-License-Identifier: AGPL-3.0-or-later
//! Wire-format types (what goes over JSON) and serde helpers for timestamps.

use serde::Serialize;
use sqlx::FromRow;
use time::{Date, OffsetDateTime};
use uuid::Uuid;

/// Timestamps: always written as RFC 3339 UTC with milliseconds
/// (`2026-12-02T10:15:30.123Z`), but parsed leniently (any RFC 3339).
pub mod ts {
    use serde::{Deserialize, Deserializer, Serializer, de, ser};
    use time::{
        OffsetDateTime, UtcOffset, format_description::FormatItem,
        format_description::well_known::Rfc3339, macros::format_description,
    };

    const OUT: &[FormatItem<'static>] =
        format_description!("[year]-[month]-[day]T[hour]:[minute]:[second].[subsecond digits:3]Z");

    pub fn serialize<S: Serializer>(v: &OffsetDateTime, s: S) -> Result<S::Ok, S::Error> {
        let text = v
            .to_offset(UtcOffset::UTC)
            .format(OUT)
            .map_err(ser::Error::custom)?;
        s.serialize_str(&text)
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<OffsetDateTime, D::Error> {
        let text = String::deserialize(d)?;
        OffsetDateTime::parse(&text, &Rfc3339).map_err(de::Error::custom)
    }

    pub mod option {
        use super::*;

        pub fn serialize<S: Serializer>(
            v: &Option<OffsetDateTime>,
            s: S,
        ) -> Result<S::Ok, S::Error> {
            match v {
                Some(v) => super::serialize(v, s),
                None => s.serialize_none(),
            }
        }

        pub fn deserialize<'de, D: Deserializer<'de>>(
            d: D,
        ) -> Result<Option<OffsetDateTime>, D::Error> {
            match Option::<String>::deserialize(d)? {
                Some(text) => OffsetDateTime::parse(&text, &Rfc3339)
                    .map(Some)
                    .map_err(de::Error::custom),
                None => Ok(None),
            }
        }
    }
}

/// Dates: `YYYY-MM-DD`.
pub mod date {
    time::serde::format_description!(plain, Date, "[year]-[month]-[day]");
    pub use plain::*;
}

#[derive(Debug, Serialize, FromRow)]
pub struct Location {
    pub id: Uuid,
    pub parent_id: Option<Uuid>,
    pub name: String,
    pub code: Option<String>,
    pub sort: i32,
    #[serde(with = "ts")]
    pub updated_at: OffsetDateTime,
    #[serde(with = "ts::option")]
    pub deleted_at: Option<OffsetDateTime>,
    pub rev: i64,
}

#[derive(Debug, Serialize, FromRow)]
pub struct Product {
    pub id: Uuid,
    pub barcode: Option<String>,
    pub name: String,
    pub brand: Option<String>,
    pub image_url: Option<String>,
    pub default_unit: String,
    pub source: String,
    pub merged_into: Option<Uuid>,
    #[serde(with = "ts")]
    pub updated_at: OffsetDateTime,
    #[serde(with = "ts::option")]
    pub deleted_at: Option<OffsetDateTime>,
    pub rev: i64,
}

#[derive(Debug, Serialize, FromRow)]
pub struct Item {
    pub id: Uuid,
    pub product_id: Uuid,
    pub location_id: Uuid,
    pub quantity: f64,
    pub unit: String,
    #[serde(with = "date::option")]
    pub expires_on: Option<Date>,
    pub note: Option<String>,
    pub added_by: Uuid,
    #[serde(with = "ts")]
    pub updated_at: OffsetDateTime,
    #[serde(with = "ts::option")]
    pub deleted_at: Option<OffsetDateTime>,
    pub rev: i64,
}

#[derive(Debug, Serialize, FromRow)]
pub struct Adjustment {
    pub id: Uuid,
    pub item_id: Uuid,
    pub delta: f64,
    pub user_id: Uuid,
    #[serde(with = "ts")]
    pub at: OffsetDateTime,
    pub rev: i64,
}

#[derive(Debug, Serialize, FromRow)]
pub struct User {
    pub id: Uuid,
    pub username: String,
    pub role: String,
    pub disabled: bool,
}

// Column lists shared by the queries. NUMERIC columns are cast to float8
// so they map to f64 without needing a decimal crate.
pub const LOCATION_COLS: &str = "id, parent_id, name, code, sort, updated_at, deleted_at, rev";
pub const PRODUCT_COLS: &str = "id, barcode, name, brand, image_url, default_unit, source, merged_into, updated_at, deleted_at, rev";
pub const ITEM_COLS: &str = "id, product_id, location_id, quantity::float8 AS quantity, unit, expires_on, note, added_by, updated_at, deleted_at, rev";
pub const ADJUSTMENT_COLS: &str = "id, item_id, delta::float8 AS delta, user_id, at, rev";
