// SPDX-License-Identifier: AGPL-3.0-or-later
//! Passwords (argon2), session tokens, and the `AuthUser` extractor.

use argon2::{
    Algorithm, Argon2, Params, Version,
    password_hash::{PasswordHasher, PasswordVerifier, phc::PasswordHash},
};
use axum::{extract::FromRequestParts, http::request::Parts};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use sha2::{Digest, Sha256};
use uuid::Uuid;

use crate::{AppState, error::AppError};

/// OWASP-listed Argon2id parameters (m=12 MiB, t=3, p=1), used for NEW hashes.
/// Slightly less memory than the crate default (19 MiB, t=2) for similar
/// strength. Existing hashes keep verifying: their PHC string carries its own
/// parameters and `verify_password` reads them from there.
fn hasher() -> Argon2<'static> {
    let params = Params::new(12 * 1024, 3, 1, None).expect("valid argon2 params");
    Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
}

/// Argon2 uses ~12 MiB per hash. At most this many run at once, so a login
/// burst cannot balloon the process (20 parallel hashes were ~480 MiB of RSS with the old settings).
const MAX_CONCURRENT_HASHES: usize = 2;
static HASH_PERMITS: tokio::sync::Semaphore =
    tokio::sync::Semaphore::const_new(MAX_CONCURRENT_HASHES);

/// Argon2 is deliberately slow and memory hungry, so run it on the blocking
/// thread pool (instead of stalling the async workers), a couple at a time.
pub async fn hash_password(password: String) -> Result<String, AppError> {
    let _permit = HASH_PERMITS
        .acquire()
        .await
        .map_err(|e| AppError::Internal(e.to_string()))?;
    tokio::task::spawn_blocking(move || {
        hasher()
            .hash_password(password.as_bytes())
            .map(|h| h.to_string())
            .map_err(|e| AppError::Internal(format!("hashing failed: {e}")))
    })
    .await
    .map_err(|e| AppError::Internal(e.to_string()))?
}

pub async fn verify_password(password: String, hash: String) -> bool {
    let Ok(_permit) = HASH_PERMITS.acquire().await else {
        return false;
    };
    tokio::task::spawn_blocking(move || {
        PasswordHash::new(&hash)
            .map(|parsed| {
                Argon2::default()
                    .verify_password(password.as_bytes(), &parsed)
                    .is_ok()
            })
            .unwrap_or(false)
    })
    .await
    .unwrap_or(false)
}

/// A fresh random token (32 bytes, base64url) and the hash we store for it.
/// Only the SHA-256 is kept in the database, so a DB leak does not leak sessions.
pub fn new_token() -> (String, Vec<u8>) {
    let mut bytes = [0u8; 32];
    rand::fill(&mut bytes);
    let token = URL_SAFE_NO_PAD.encode(bytes);
    let hash = hash_token(&token);
    (token, hash)
}

pub fn hash_token(token: &str) -> Vec<u8> {
    Sha256::digest(token.as_bytes()).to_vec()
}

/// The authenticated caller. Add it as a handler argument to require login.
#[derive(Debug, Clone)]
pub struct AuthUser {
    pub id: Uuid,
    pub household_id: Uuid,
    pub username: String,
    pub is_admin: bool,
    pub token_hash: Vec<u8>,
}

impl FromRequestParts<AppState> for AuthUser {
    type Rejection = AppError;

    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, AppError> {
        let header = parts
            .headers
            .get(axum::http::header::AUTHORIZATION)
            .and_then(|v| v.to_str().ok())
            .ok_or(AppError::Unauthorized)?;
        let token = header
            .strip_prefix("Bearer ")
            .ok_or(AppError::Unauthorized)?;
        let token_hash = hash_token(token.trim());

        // Disabled users are rejected here too, as a second line of defence
        // next to deleting their sessions.
        let row: Option<(Uuid, Uuid, String, String, bool)> = sqlx::query_as(
            "SELECT u.id, u.household_id, u.username, u.role,
                    s.last_seen < now() - interval '1 hour'
             FROM sessions s JOIN users u ON u.id = s.user_id
             WHERE s.token_hash = $1 AND NOT u.disabled",
        )
        .bind(&token_hash)
        .fetch_optional(&state.pool)
        .await?;
        let (id, household_id, username, role, stale) = row.ok_or(AppError::Unauthorized)?;

        // Touch last_seen at most once an hour to avoid a write per request.
        if stale {
            sqlx::query("UPDATE sessions SET last_seen = now() WHERE token_hash = $1")
                .bind(&token_hash)
                .execute(&state.pool)
                .await?;
        }
        Ok(AuthUser {
            id,
            household_id,
            username,
            is_admin: role == "admin",
            token_hash,
        })
    }
}
